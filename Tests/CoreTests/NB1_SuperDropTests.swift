import CryptoKit
import Foundation
import Testing

@testable import SuperExplorerCore

/// NB1: Super Drop's rule book (`docs/superdrop/RULEBOOK.md`) and its sample files (`docs/superdrop/samples/*.json`), which the Windows app
/// runs as its own tests. Every sample is checked here; the samples were written by an independent implementation (Python).
private enum Samples {
    static let folder: URL = {
        var url = URL(fileURLWithPath: #filePath)
        while url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
            let candidate = url.appendingPathComponent("docs/superdrop/samples")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        fatalError("docs/superdrop/samples not found above \(#filePath)")
    }()

    static func load(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func hex(_ text: String) -> Data {
        var data = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            data.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return data
    }
}

@Suite("NB1 · Super Drop IDs, hellos, pictures and the map")
struct NB1_SuperDropTests {
    @Test func idVectors() throws {
        let doc = try Samples.load("ids.json")
        let vectors = try #require(doc["vectors"] as? [[String: Any]])
        #expect(vectors.count >= 3)
        for v in vectors {
            let pub = Samples.hex(v["public_key_x963_hex"] as! String)
            let id = try #require(SuperDropID.make(publicKeyX963: pub), "\(v["name"]!)")
            #expect(id.string == v["id"] as? String)
            #expect(id.shortString == v["short_id"] as? String)
            #expect(id.hex == v["id_bytes_hex"] as? String)
            #expect(id.instanceName == v["instance_name"] as? String)
            #expect(SuperDropID.parse(id.string) == id)
            // the committed test-only private key really is the key of that public key
            let scalar = Samples.hex(v["test_only_private_key_scalar_hex"] as! String)
            let key = try P256.Signing.PrivateKey(rawRepresentation: scalar)
            #expect(key.publicKey.x963Representation == pub)
        }
    }

    @Test func idParsing() throws {
        let doc = try Samples.load("ids.json")
        for c in try #require(doc["parse"] as? [[String: Any]]) {
            let text = c["text"] as! String
            #expect((SuperDropID.parse(text) != nil) == (c["valid"] as! Bool), "\(text) — \(c["why"] ?? "")")
        }
        for c in try #require(doc["instance_names"] as? [[String: Any]]) {
            let text = c["text"] as! String
            let expected = (c["id"] as? String).flatMap { SuperDropID.parse($0) }
            #expect(SuperDropID.parse(instanceName: text) == expected, "\(text)")
        }
    }

    @Test func publicKeysThatAreNotKeys() {
        #expect(SuperDropID.make(publicKeyX963: Data(repeating: 4, count: 65)) == nil, "not on the curve")
        #expect(SuperDropID.make(publicKeyX963: Data(repeating: 0, count: 64)) == nil)
        #expect(SuperDropID.make(publicKeyX963: Data()) == nil)
    }

    @Test func base32() {
        // RFC 4648 section 10 vectors, without padding
        for (plain, coded) in [("", ""), ("f", "MY"), ("fo", "MZXQ"), ("foo", "MZXW6"), ("foob", "MZXW6YQ"), ("fooba", "MZXW6YTB"), ("foobar", "MZXW6YTBOI")] {
            #expect(SuperDropBase32.encode(Array(plain.utf8)) == coded)
            #expect(SuperDropBase32.decode(coded).map { String(decoding: $0, as: UTF8.self) } == plain)
        }
        #expect(SuperDropBase32.decode("mzxw6") == nil)
        #expect(SuperDropBase32.decode("MZXW6=") == nil)
        #expect(SuperDropBase32.decode("MZXW1") == nil)
    }

    @Test func pictures() throws {
        let doc = try Samples.load("identicon.json")
        let vectors = try #require(doc["vectors"] as? [[String: Any]])
        #expect(vectors.count >= 6)
        for v in vectors {
            let id = try #require(SuperDropID.parse(v["id"] as! String))
            #expect(id.hex == v["id_bytes_hex"] as? String)
            let picture = SuperDropIdenticon(id: id)
            #expect(picture.rows == v["rows"] as? [String], "\(v["id"]!)")
            #expect(picture.hueIndex == v["hue_index"] as? Int)
            #expect(picture.hueName == v["hue_name"] as? String)
            #expect(picture.cells.allSatisfy { $0[0] == $0[4] && $0[1] == $0[3] }, "mirrored")
        }
    }

    private func decode(_ hex: String) -> Result<SuperDropHello, SuperDropHelloRejection> {
        SuperDropHello.decode(txt: Samples.hex(hex))
    }

    @Test func goodAndBadRecords() throws {
        let doc = try Samples.load("txt.json")
        let cases = try #require(doc["decode"] as? [[String: Any]])
        #expect(cases.count >= 30)
        for c in cases {
            let name = c["name"] as! String
            let expect = c["expect"] as! [String: Any]
            let result = decode(c["txt_hex"] as! String)
            if expect["result"] as? String == "ok" {
                guard case .success(let hello) = result else {
                    Issue.record("\(name): expected a hello, got \(result)")
                    continue
                }
                #expect(hello.version == expect["v"] as? Int, "\(name)")
                #expect(hello.id.string == expect["id"] as? String, "\(name)")
                #expect(hello.name == expect["n"] as? String, "\(name)")
                #expect(hello.os.token == expect["os"] as? String, "\(name)")
                #expect(hello.model == expect["md"] as? String, "\(name)")
            } else {
                let reason = expect["reason"] as! String
                guard case .failure(let why) = result else {
                    Issue.record("\(name): expected a rejection (\(reason)), got \(result)")
                    continue
                }
                #expect(Self.reasonName(why) == reason, "\(name)")
            }
        }
    }

    private static func reasonName(_ r: SuperDropHelloRejection) -> String {
        switch r {
        case .malformed: "malformed"
        case .notSuperDrop: "not-super-drop"
        case .badVersion: "bad-version"
        case .badID: "bad-id"
        }
    }

    @Test func whatAComputerAnnounces() throws {
        let doc = try Samples.load("txt.json")
        for c in try #require(doc["encode"] as? [[String: Any]]) {
            let h = c["hello"] as! [String: Any]
            let hello = SuperDropHello(
                version: h["v"] as! Int, id: try #require(SuperDropID.parse(h["id"] as! String)), name: h["n"] as! String,
                os: SuperDropOS(token: h["os"] as! String), model: h["md"] as? String)
            #expect(hello.txtData() == Samples.hex(c["txt_hex"] as! String), "\(c["name"]!)")
            // and a receiver reads it back
            guard case .success(let back) = SuperDropHello.decode(txt: hello.txtData()) else {
                Issue.record("\(c["name"]!) does not read back")
                continue
            }
            #expect(back.id == hello.id)
            #expect(back.os == hello.os)
        }
    }

    @Test func announcedNameNeverPassesTheLimit() {
        let id = SuperDropID(bytes: Array(repeating: 7, count: 20))!
        for name in ["", "a", String(repeating: "a", count: 200), String(repeating: "é", count: 100), String(repeating: "日本", count: 50), "👨‍👩‍👧‍👦" + String(repeating: "x", count: 70)] {
            let hello = SuperDropHello(id: id, name: name, os: .mac)
            #expect(SuperDropName.forWire(name).utf8.count <= 63)
            #expect(hello.txtData().count <= SuperDropHello.maxRecordBytes)
            #expect(String(data: Data(hello.entries[2].value), encoding: .utf8) != nil)
        }
    }

    @Test func slots() throws {
        let doc = try Samples.load("slots.json")
        let me = SuperDropID(bytes: Array(repeating: 0, count: 20))!
        for s in try #require(doc["scenarios"] as? [[String: Any]]) {
            var book = SuperDropPeerBook(me: me)
            var ids: [String: SuperDropID] = [:]
            func id(_ name: String) -> SuperDropID {
                if let known = ids[name] { return known }
                var bytes = Array(repeating: UInt8(0), count: 20)
                bytes[0] = UInt8(ids.count + 1)
                ids[name] = SuperDropID(bytes: bytes)
                return ids[name]!
            }
            for event in s["events"] as! [String] {
                let parts = event.split(separator: " ").map(String.init)
                if parts[0] == "add" {
                    book.upsert(SuperDropHello(id: id(parts[1]), name: parts[1], os: .mac))
                } else {
                    book.remove(id(parts[1]))
                }
            }
            let expected = s["slots"] as! [String: Int]
            #expect(book.peers.count == expected.count, "\(s["name"]!)")
            for (name, slot) in expected { #expect(book.peers[id(name)]?.slot == slot, "\(s["name"]!): \(name)") }
            for (name, ring) in (s["rings"] as? [String: [Int]]) ?? [:] {
                let p = SuperDropMapSlots.position(of: expected[name]!)
                #expect([p.ring, p.index] == ring, "\(s["name"]!): \(name)")
            }
        }
    }

    @Test func peerBookKeepsPlacesAndNeverHoldsMe() {
        let me = SuperDropID(bytes: Array(repeating: 1, count: 20))!
        let other = SuperDropID(bytes: Array(repeating: 2, count: 20))!
        var book = SuperDropPeerBook(me: me)
        #expect(book.upsert(SuperDropHello(id: me, name: "Me", os: .mac)) == .unchanged)
        #expect(book.peers.isEmpty)
        #expect(book.upsert(SuperDropHello(id: other, name: "A", os: .windows)) == .added(other))
        #expect(book.upsert(SuperDropHello(id: other, name: "A", os: .windows)) == .unchanged)
        #expect(book.upsert(SuperDropHello(id: other, name: "Renamed", os: .windows)) == .updated(other))
        #expect(book.peers[other]?.slot == 0)
        #expect(book.remove(other) == .removed(other))
        #expect(book.remove(other) == .unchanged)
    }

    @Test func manyComputersKeepEverySlotDistinct() {
        let me = SuperDropID(bytes: Array(repeating: 0, count: 20))!
        var book = SuperDropPeerBook(me: me)
        for i in 1...40 {
            var bytes = Array(repeating: UInt8(0), count: 20)
            bytes[0] = UInt8(i)
            book.upsert(SuperDropHello(id: SuperDropID(bytes: bytes)!, name: "PC \(i)", os: .windows))
        }
        #expect(Set(book.peers.values.map(\.slot)).count == 40)
        #expect(SuperDropMapSlots.position(of: 8).ring == 1)
        #expect(SuperDropMapSlots.position(of: 24) == (2, 0, 24))
        #expect(Set((0..<8).map { SuperDropMapSlots.angle(of: $0) }).count == 8)
    }

    @Test func cloneRule() throws {
        let doc = try Samples.load("clone.json")
        for c in try #require(doc["cases"] as? [[String: Any]]) {
            let verdict = SuperDropCloneRule.verdict(
                hasKey: c["has_key"] as! Bool, storedHardware: c["stored"] as? String, currentHardware: c["current"] as? String)
            let name: String
            switch verdict {
            case .makeNew: name = "make-new"
            case .keep: name = "keep"
            case .cloned: name = "cloned"
            }
            #expect(name == c["verdict"] as? String, "\(c)")
        }
    }

    @Test func aSuperDropPaneIsNeitherATerminalNorAFolderView() {
        var state = BrowserState(startPath: URL(fileURLWithPath: "/tmp"))
        let id = state.activePane.id
        state.mutatePane(id) { $0.viewMode = PaneViewMode.superDrop }
        let pane = state.activePane
        #expect(pane.isSuperDrop && !pane.isTerminal && !pane.listsFolder)
        #expect(state.activeTab.terminalPanes.isEmpty)
        state.leaveSuperDrop(id)
        #expect(state.activePane.viewMode == "list" && state.activePane.listsFolder)
    }
}
