import Foundation
import Testing

@testable import SuperExplorerCore

private func id(_ n: UInt8) -> SuperDropID { SuperDropID(bytes: Array(repeating: n, count: 20))! }
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func tempFolder() -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb10-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private enum Sample {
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

private func place(_ dict: Any?) -> SuperDropPlacement {
    let d = dict as! [String: Any]
    return SuperDropPlacement(angle: (d["angle"] as! NSNumber).doubleValue, distance: (d["distance"] as! NSNumber).doubleValue)
}

@Suite("NB10 · places on the map")
struct NB10_PlacementTests {
    @Test func theSampleVectors() throws {
        let doc = try Sample.load("placements.json")
        for c in try #require(doc["points"] as? [[String: Any]]) {
            let arrangement = SuperDropArrangement(shrink: (c["shrink"] as! NSNumber).doubleValue)
            let p = arrangement.point(of: SuperDropPlacement(angle: (c["angle"] as! NSNumber).doubleValue, distance: (c["distance"] as! NSNumber).doubleValue))
            let want = c["point"] as! [Double]
            #expect(abs(p.x - want[0]) < 0.01 && abs(p.y - want[1]) < 0.01, "\(c)")
        }
        for c in try #require(doc["clamp"] as? [[String: Any]]) {
            let got = SuperDropArrangement().clamped(SuperDropPlacement(angle: (c["angle"] as! NSNumber).doubleValue, distance: (c["distance"] as! NSNumber).doubleValue))
            #expect(got == place(c["clamped"]), "\(c)")
        }
        let cases = try #require(doc["settle"] as? [[String: Any]])
        #expect(cases.count >= 8)
        for c in cases {
            let arrangement = SuperDropArrangement(shrink: (c["shrink"] as! NSNumber).doubleValue)
            let others = (c["others"] as! [Any]).map { arrangement.point(of: place($0)) }
            let got = arrangement.settle(place(c["drop"]), others: others)
            let want = place(c["settled"])
            #expect(abs(got.angle - want.angle) < 0.00011 && abs(got.distance - want.distance) < 0.00011, "\(c["name"]!): \(got) != \(want)")
        }
        for c in try #require(doc["slots"] as? [[String: Any]]) {
            let arrangement = SuperDropArrangement()
            let placed = (c["placed"] as! [Any]).map { arrangement.point(of: place($0)) }
            let taken = Set((c["taken"] as! [Int]))
            #expect(arrangement.nextFreeSlot(taken: taken, placed: placed) == c["next"] as? Int, "\(c["name"]!)")
        }
    }

    @Test func pointAndPlaceAreInverses() {
        let a = SuperDropArrangement(shrink: 0.9)
        for angle in stride(from: 0.0, to: 1.0, by: 0.07) {
            for distance in [0.6, 1.0, 1.7, 2.5, 3.0] {
                let p = SuperDropPlacement(angle: angle, distance: distance)
                let back = a.placement(at: a.point(of: p))
                #expect(abs(back.angle - angle) < 0.001 || abs(abs(back.angle - angle) - 1) < 0.001, "\(p) -> \(back)")
                #expect(abs(back.distance - distance) < 0.001, "\(p) -> \(back)")
            }
        }
    }

    @Test func aFreePlaceIsKeptAndSurvivesAResize() {
        let big = SuperDropArrangement(shrink: 1)
        let small = SuperDropArrangement(shrink: 0.88)
        let p = SuperDropPlacement(angle: 0.3, distance: 1.6)
        #expect(big.settle(p, others: []) == p)
        #expect(small.settle(p, others: []) == p)  // the same place in rings, so the same on the next window size
        let b = big.point(of: p)
        let s = small.point(of: p)
        #expect(abs(b.x) > abs(s.x) || abs(b.y) > abs(s.y))
    }

    @Test func nothingEverEndsUnderMeOrOnAnotherComputer() {
        let a = SuperDropArrangement()
        var others: [SuperDropPoint] = []
        // drop twenty computers all on the same spot, one after another: every one ends clear of me and of the others
        for _ in 0..<20 {
            let settled = a.settle(SuperDropPlacement(angle: 0.25, distance: 1.0), others: others)
            let point = a.point(of: settled)
            #expect(!a.collides(point, others: others))
            #expect(settled.distance >= SuperDropArrangement.minDistance && settled.distance <= SuperDropArrangement.maxDistance)
            others.append(point)
        }
        // and a drop on the middle goes off this computer
        let middle = a.settle(SuperDropPlacement(angle: 0, distance: 0), others: [])
        #expect(!a.collides(a.point(of: middle), others: []))
    }

    @Test func settlingIsDeterministic() {
        let a = SuperDropArrangement()
        let others = [a.point(of: SuperDropPlacement(angle: 0.25, distance: 1))]
        let first = a.settle(SuperDropPlacement(angle: 0.26, distance: 1), others: others)
        for _ in 0..<5 { #expect(a.settle(SuperDropPlacement(angle: 0.26, distance: 1), others: others) == first) }
    }

    @Test func aStepOfTheKeyboardMovesTheComputer() {
        let a = SuperDropArrangement()
        let start = SuperDropPlacement(angle: 0.25, distance: 1.5)
        let here = a.point(of: start)
        let right = a.point(of: a.moved(start, dx: 1, dy: 0, others: []))
        #expect(abs((right.x - here.x) - SuperDropArrangement.keyboardStep) < 1, "\(here) -> \(right)")
        let farther = a.point(of: a.steppedAlongRay(start, closer: false, others: []))
        #expect(farther.x > here.x)
        let closer = a.point(of: a.steppedAlongRay(start, closer: true, others: []))
        #expect(closer.x < here.x)
    }

    @Test func aHandPlacedComputerMakesTheNearbySlotsWait() {
        let a = SuperDropArrangement()
        var book = SuperDropPeerBook(me: id(0))
        book.upsert(SuperDropHello(id: id(1), name: "A", os: .mac))
        #expect(book.peers[id(1)]?.slot == 0)
        // the person drags B right onto slot 0's place: the next automatic computer does not land beside it
        book.upsert(SuperDropHello(id: id(2), name: "B", os: .mac))
        book.placements = [id(2): SuperDropPlacement(angle: SuperDropMapSlots.angle(of: 1), distance: 1)]
        #expect(book.peers[id(2)]?.placement != nil)
        book.upsert(SuperDropHello(id: id(3), name: "C", os: .mac))
        let slot = book.peers[id(3)]!.slot
        let points = book.placedPoints()
        #expect(!points.contains { SuperDropArrangement.blocksCollide(a.point(ofSlot: slot), $0) })
        #expect(slot != 0 && slot != 1)
        // a computer that was placed gives its slot back; Reset Arrangement puts every computer at an automatic place
        book.resetPlacements()
        #expect(book.peers.values.allSatisfy { $0.placement == nil })
        #expect(Set(book.peers.values.map(\.slot)).count == 3)
    }

    @Test func aPlacementIsKnownTheMomentTheComputerAppears() {
        var book = SuperDropPeerBook(me: id(0))
        let place = SuperDropPlacement(angle: 0.6, distance: 2)
        book.placements = [id(5): place]
        book.upsert(SuperDropHello(id: id(5), name: "A", os: .mac))
        #expect(book.peers[id(5)]?.placement == place)
        // a computer that is gone and back keeps it (the placements belong to the book's owner, not to the announcement)
        book.remove(id(5))
        book.upsert(SuperDropHello(id: id(5), name: "A", os: .mac))
        #expect(book.peers[id(5)]?.placement == place)
    }
}

@Suite("NB10 · what this Mac remembers about places")
struct NB10_StoreTests {
    @Test func placementsAndLastSeenAreKept() {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SuperDropArrangementStore(settings: SettingsStore(userData: root))
        store.update { book in
            book.setPlacement(SuperDropPlacement(angle: 0.4, distance: 2), for: id(1), at: now)
            book.noteSeen(id(2), at: now, os: "win", model: nil)
        }
        let again = SuperDropArrangementStore(settings: SettingsStore(userData: root)).book()
        #expect(again.placement(of: id(1)) == SuperDropPlacement(angle: 0.4, distance: 2))
        #expect(again.entry(id(2))?.seen == now.rounded())
        #expect(again.entry(id(2))?.os == "win")
        #expect(again.placements.keys.contains(id(1)) && !again.placements.keys.contains(id(2)))
    }

    @Test func aNewerSightingWinsAnOlderOneNeverMovesItBack() {
        var book = SuperDropArrangementBook()
        book.noteSeen(id(1), at: now, os: "mac", model: nil)
        book.noteSeen(id(1), at: now.addingTimeInterval(-500), os: "mac", model: nil)
        #expect(book.entry(id(1))?.seen == now)
    }

    @Test func resetKeepsWhatWasSeen() {
        var book = SuperDropArrangementBook()
        book.setPlacement(SuperDropPlacement(angle: 0.1, distance: 1), for: id(1), at: now)
        book.noteSeen(id(1), at: now, os: "mac", model: nil)
        book.resetPlacements()
        #expect(book.placement(of: id(1)) == nil && book.entry(id(1)) != nil)
        book.forget(id(1))
        #expect(book.entry(id(1)) == nil)
    }

    @Test func itHoldsFiveHundredAndTheOneUnseenLongestGoesFirst() {
        var book = SuperDropArrangementBook()
        for n in 0..<(SuperDropArrangementBook.maxEntries + 5) {
            var bytes = [UInt8](repeating: 0, count: 20)
            bytes[0] = UInt8(n >> 8)
            bytes[1] = UInt8(n & 255)
            book.noteSeen(SuperDropID(bytes: bytes)!, at: now.addingTimeInterval(Double(n)), os: nil, model: nil)
        }
        #expect(book.entries.count == SuperDropArrangementBook.maxEntries)
        #expect(book.entries.first?.seen == now.addingTimeInterval(5))  // the five oldest are gone
    }

    @Test func aDamagedFileIsNoPlacementsAndNeverACrash() throws {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(userData: root)
        let url = try settings.fileURL(SuperDropArrangementStore.namespace)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        for junk in ["", "not json", "[1,2,3]", "{\"entries\": 7}", "{\"entries\": [1, \"x\", null]}", "{\"entries\": [{\"id\": \"nope\"}]}"] {
            try Data(junk.utf8).write(to: url)
            let book = SuperDropArrangementStore(settings: settings).book()
            #expect(book.entries.isEmpty, "\(junk)")
        }
        // one bad entry does not take the good ones with it; a place that is not a number is no place
        let good = id(3).string
        try Data("{\"entries\": [{\"id\": \"zzz\"}, {\"id\": \"\(good)\", \"seen\": 5, \"placement\": {\"angle\": 7.25, \"distance\": 99}}]}".utf8).write(to: url)
        let book = SuperDropArrangementStore(settings: settings).book()
        #expect(book.entries.count == 1)
        #expect(book.placement(of: id(3)) == SuperDropPlacement(angle: 0.25, distance: SuperDropArrangement.maxDistance))
    }
}

@Suite("NB10 · last seen")
struct NB10_LastSeenTests {
    @Test func theWordsComeFromTheSystemFormatter() {
        let en = Locale(identifier: "en_US")
        #expect(SuperDropLastSeen.relative(since: now.addingTimeInterval(-7200), now: now, locale: en) == "2 hours ago")
        #expect(SuperDropLastSeen.relative(since: now.addingTimeInterval(-86400), now: now, locale: en) == "yesterday")
        #expect(SuperDropLastSeen.relative(since: now.addingTimeInterval(-120), now: now, locale: en) == "2 minutes ago")
        // a date in the future (a clock that moved back) is never "in 3 hours"
        #expect(SuperDropLastSeen.relative(since: now.addingTimeInterval(3600), now: now, locale: en) == SuperDropLastSeen.relative(since: now, now: now, locale: en))
        #expect(SuperDropLastSeen.text(since: now.addingTimeInterval(-7200), now: now, locale: en).hasSuffix("2 hours ago"))
    }

    @Test func aComputerGoesGreyAndComesBack() {
        var book = SuperDropPeerBook(me: id(0))
        let hello = SuperDropHello(id: id(1), name: "ANNA-MBP", os: .mac)
        book.upsert(hello)
        #expect(book.peers[id(1)]?.isOffline == false)
        book.markOffline(hello, lastSeen: now)
        #expect(book.peers[id(1)]?.isOffline == true && book.peers[id(1)]?.lastSeen == now)
        let slot = book.peers[id(1)]!.slot
        // coming back is normal at once, in the same place
        #expect(book.upsert(hello) == .updated(id(1)))
        #expect(book.peers[id(1)]?.isOffline == false && book.peers[id(1)]?.slot == slot)
        // un-trusted and gone: removed
        book.markOffline(hello, lastSeen: now)
        book.remove(id(1))
        #expect(book.peers[id(1)] == nil)
    }
}

@Suite("NB10 · my own name and colour")
struct NB10_ProfileTests {
    @Test func theColourKeyIsWrittenAfterTheModelAndBeforeVis() {
        let h = SuperDropHello(id: id(1), name: "Anna Studio", os: .mac, model: "MacBookPro", colour: "teal")
        #expect(h.entries.map(\.key) == ["v", "id", "n", "os", "md", "c"])
        guard case .success(let back) = SuperDropHello.decode(txt: h.txtData()) else { Issue.record("no read"); return }
        #expect(back.colour == "teal" && back.name == "Anna Studio")
        // trusted-only says nothing of the colour
        let trusted = SuperDropHello(id: id(1), name: "Anna Studio", os: .mac, visibility: .trustedOnly, colour: "teal")
        #expect(trusted.entries.map(\.key) == ["v", "id", "os", "vis"])
        // a hello without a colour is today's record
        #expect(SuperDropHello(id: id(1), name: "A", os: .mac).entries.map(\.key) == ["v", "id", "n", "os"])
        // a colour that is none of the eight is not made
        #expect(SuperDropHello(id: id(1), name: "A", os: .mac, colour: "magenta").colour == nil)
        #expect(SuperDropHello(id: id(1), name: "A", os: .mac, colour: "TEAL").colour == "teal")
    }

    @Test func theSampleRecords() throws {
        let doc = try Sample.load("txt.json")
        for c in try #require(doc["colour_decode"] as? [[String: Any]]) {
            let expect = c["expect"] as! [String: Any]
            guard case .success(let hello) = SuperDropHello.decode(txt: Sample.hex(c["txt_hex"] as! String)) else { Issue.record("\(c["name"]!)"); continue }
            #expect(hello.colour == expect["c"] as? String, "\(c["name"]!)")
            #expect(hello.name == "OFFICE-PC")
        }
        for c in try #require(doc["colour_encode"] as? [[String: Any]]) {
            let h = c["hello"] as! [String: Any]
            let hello = SuperDropHello(
                id: try #require(SuperDropID.parse(h["id"] as! String)), name: h["n"] as! String, os: SuperDropOS(token: h["os"] as! String), model: h["md"] as? String,
                visibility: (h["vis"] as? String) == "trusted" ? .trustedOnly : .everyone, colour: h["c"] as? String)
            #expect(hello.txtData() == Sample.hex(c["txt_hex"] as! String), "\(c["name"]!)")
        }
    }

    @Test func aChosenColourReplacesTheHueButNeverThePattern() throws {
        let doc = try Sample.load("identicon.json")
        let vectors = try #require(doc["vectors"] as? [[String: Any]])
        for c in try #require(doc["chosen"] as? [[String: Any]]) {
            let id = try #require(SuperDropID.parse(c["id"] as! String))
            let own = SuperDropIdenticon(id: id)
            let chosen = SuperDropIdenticon(id: id, chosen: c["chosen"] as? String)
            #expect(chosen.rows == own.rows)
            #expect(chosen.hueIndex == own.hueIndex)  // the ID's hue is still known
            if let index = c["drawn_hue_index"] as? Int {
                #expect(chosen.drawnHueIndex == index)
            } else {
                #expect(chosen.drawnHueIndex == own.hueIndex)
            }
            if let v = vectors.first(where: { $0["id"] as? String == id.string }) { #expect(chosen.rows == v["rows"] as? [String]) }
        }
    }

    @Test func aTypedNameIsCleanedAndCutLikeAnyOther() {
        #expect(SuperDropProfile(name: "  Anna Studio ").name == "Anna Studio")
        #expect(SuperDropProfile(name: "").name == nil)
        #expect(SuperDropProfile(name: " \t \n ").name == nil)
        let long = String(repeating: "é", count: 100)
        #expect(SuperDropProfile(name: long).name!.utf8.count <= 63)
        #expect(SuperDropProfile.isAtLimit(String(repeating: "a", count: 63)))
        #expect(!SuperDropProfile.isAtLimit("Anna"))
        #expect(SuperDropProfile(name: "A\u{202E}B").name == "AB")
        let me = id(9)
        #expect(SuperDropProfile().effectiveName(computerName: "Valon's Mac", id: me) == "Valon's Mac")
        #expect(SuperDropProfile(name: "Anna Studio").effectiveName(computerName: "Valon's Mac", id: me) == "Anna Studio")
        #expect(SuperDropProfile().effectiveName(computerName: "", id: me) == SuperDropName.fallback(for: me))
    }

    @Test func theStoreKeepsItAndAHelperOnlyReads() {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(userData: root)
        SuperDropProfileStore(settings: settings).update {
            $0.name = "Anna Studio"
            $0.colour = "Teal"
        }
        let helper = SuperDropProfileStore(settings: settings, readOnly: true)
        #expect(helper.profile() == SuperDropProfile(name: "Anna Studio", colour: "teal"))
        helper.update { $0.name = "Changed by the helper" }
        #expect(helper.profile().name == "Anna Studio")
        // a damaged file is no choice: the computer name and the ID's colour, as before
        try? Data("{broken".utf8).write(to: (try? settings.fileURL(SuperDropProfileStore.namespace)) ?? root)
        #expect(helper.profile() == SuperDropProfile())
    }
}

extension Date {
    fileprivate func rounded() -> Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded()) }
}
