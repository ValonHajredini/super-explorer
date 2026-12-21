import CryptoKit
import Foundation
import Testing

@testable import SuperExplorerCore

private func hex(_ text: String) -> [UInt8] { SuperDropHex.decode(text)! }
private func vectors() throws -> [String: Any] { try FrameSamples.load("passon.json") }
private func date(_ unix: Int) -> Date { Date(timeIntervalSince1970: Double(unix)) }
private func tok(_ byte: UInt8) -> [UInt8] { [UInt8](repeating: byte, count: 12) }
private func num(_ n: Int) -> [UInt8] { var b = [UInt8](repeating: 0, count: 16); b[15] = UInt8(n & 0xFF); b[14] = UInt8((n >> 8) & 0xFF); return b }

@Suite("NB16 · the relay's decisions, limits and the who-is-near message")
struct NB16_SuperDropPassOnRulesTests {
    // MARK: the samples' relay cases

    @Test func everyRelayCaseOfTheSamplesIsDecidedTheSameWay() throws {
        let cases = try #require(try vectors()["relayCases"] as? [[String: Any]])
        for item in cases {
            var relay = SuperDropPassOnRelay()
            for seen in item["seen"] as! [String] { _ = relay.seen.insert(hex(seen), now: date(item["now"] as! Int)) }
            let decision = relay.decide(
                hex(item["envelope"] as! String), now: date(item["now"] as! Int), myTokens: Set(item["mine"] as! [String]),
                passesForOthers: item["passes"] as! Bool, nobodyHere: item["nobody"] as! Bool)
            let word: String
            switch decision {
            case .open: word = "open"
            case .pass: word = "pass"
            case .drop(let why): word = why.rawValue
            }
            #expect(word == (item["expected"] as! String), "\(item["name"] as! String)")
        }
    }

    // MARK: hops

    private func question() throws -> SuperDropPassOnEnvelope {
        let item = try #require(try (vectors()["envelopes"] as? [[String: Any]])?.first { $0["name"] as? String == "question" })
        return try SuperDropPassOnEnvelope.parse(hex(item["envelope"] as! String)).get()
    }

    @Test func aChainOfRelaysEndsAfterTheHopLimit() throws {
        // a message starts with 2; the sender's own transmission is the first of three, so the third computer in the chain cannot pass it on
        var envelope = try question()
        let now = date(1_800_000_010)
        var passes = 0
        while true {
            var relay = SuperDropPassOnRelay()   // a new computer every time: only the hops can stop it
            guard case .pass(let next) = relay.decide(envelope.bytes, now: now, myTokens: [], passesForOthers: true) else { break }
            passes += 1
            #expect(next.header.hops == envelope.header.hops - 1)
            envelope = next
            #expect(passes <= 10)
        }
        #expect(passes == Int(SuperDropPassOn.initialHops))
        #expect(SuperDropPassOn.maxSteps == 3)
    }

    @Test func theHopsOnlyGoDown() throws {
        let envelope = try question()
        var bytes = envelope.bytes
        bytes[18] = 3
        #expect(SuperDropPassOnEnvelope.parse(bytes) == .failure(.malformed))   // never increased, never above the start
    }

    // MARK: the seen set

    @Test func theSeenSetIsBoundedAndExpires() {
        var seen = SuperDropPassOnNumbers(capacity: 4, seconds: 60)
        let t0 = date(1000)
        for n in 1...10 {
            let fresh = seen.insert(num(n), now: t0)
            #expect(fresh) }
        #expect(seen.count == 4)
        let r30826 = seen.insert(num(10), now: t0)
        #expect(r30826 == false)       // the newest is kept
        let r36517 = seen.insert(num(1), now: t0)
        #expect(r36517)                  // the oldest were pushed out: asked about again, new
        // expiry: after 60 s the number is forgotten, and the set empties itself
        var other = SuperDropPassOnNumbers(capacity: 4, seconds: 60)
        let r19315 = other.insert(num(1), now: t0)
        #expect(r19315)
        let r61955 = other.insert(num(1), now: date(1059))
        #expect(r61955 == false)
        let r99259 = other.insert(num(1), now: date(1061))
        #expect(r99259)
        #expect(SuperDropPassOnLimits.seenCapacity == 512)
    }

    @Test func aDuplicateIsDroppedByARelayEvenIfItWasPassedOnBefore() throws {
        var relay = SuperDropPassOnRelay()
        let e = try question()
        let now = date(1_800_000_010)
        guard case .pass = relay.decide(e.bytes, now: now, myTokens: [], passesForOthers: true) else { Issue.record("first pass"); return }
        let r79307 = relay.decide(e.bytes, now: now, myTokens: [], passesForOthers: true)
        #expect(r79307 == .drop(.duplicate))
        #expect(relay.counts.passed == 1)
        #expect(relay.counts.dropped["duplicate"] == 1)
    }

    // MARK: rate limits

    @Test func theRateLimitIsPerRecipientAndInTotalAndSlides() {
        var rate = SuperDropPassOnRate(perKey: 3, total: 5)
        let t0 = date(1000)
        for _ in 0..<3 {
            let ok = rate.allow(key: "a", now: t0)
            #expect(ok)
        }
        let r53462 = rate.allow(key: "a", now: t0)
        #expect(r53462 == false)          // the fourth for "a" in the minute
        let b1 = rate.allow(key: "b", now: t0)
        #expect(b1)
        let b2 = rate.allow(key: "b", now: t0)
        #expect(b2)
        let r38388 = rate.allow(key: "c", now: t0)
        #expect(r38388 == false)         // five in all: the total
        #expect(rate.used(now: t0) == 5)                         // a refused one is not counted
        let r90386 = rate.allow(key: "a", now: date(1061))
        #expect(r90386)           // a minute later
        #expect(SuperDropPassOnLimits.perRecipientPerMinute == 6 && SuperDropPassOnLimits.totalPerMinute == 30)
    }

    @Test func aRelayStopsPassingForOneRecipientPastTheLimit() throws {
        var relay = SuperDropPassOnRelay()
        let base = try question()
        let now = date(1_800_000_010)
        var passed = 0
        for n in 0..<20 {
            var h = base.header
            h.number = num(n + 1)
            let e = SuperDropPassOnEnvelope(header: h, sealed: base.sealed)
            if case .pass = relay.decide(e.bytes, now: now, myTokens: [], passesForOthers: true) { passed += 1 }
        }
        #expect(passed == SuperDropPassOnLimits.perRecipientPerMinute)
        #expect(relay.counts.dropped["rateLimited"] == 20 - passed)
    }

    @Test func theSwitchAndNobodyStopPassingButNotOpeningMyOwn() throws {
        let e = try question()
        let now = date(1_800_000_010)
        let mine = SuperDropSignal.hex(e.header.recipient)
        var a = SuperDropPassOnRelay()
        let r5052 = a.decide(e.bytes, now: now, myTokens: [], passesForOthers: false)
        #expect(r5052 == .drop(.switchedOff))
        var b = SuperDropPassOnRelay()
        let r20279 = b.decide(e.bytes, now: now, myTokens: [], passesForOthers: true, nobodyHere: true)
        #expect(r20279 == .drop(.nobody))
        var c = SuperDropPassOnRelay()
        let r97636 = c.decide(e.bytes, now: now, myTokens: [mine], passesForOthers: false, nobodyHere: true)
        #expect(r97636 == .open)
        var d = SuperDropPassOnRelay()
        let r52610 = d.decide(e.bytes, now: now, myTokens: [], passesForOthers: true, anyoneToPassTo: false)
        #expect(r52610 == .drop(.noOneToPassTo))
    }

    // MARK: replay at the receiver

    @Test func aReplayIsRefusedByTheReceiversNumberSet() {
        var replay = SuperDropPassOnNumbers(capacity: SuperDropPassOnLimits.replayCapacity, seconds: SuperDropPassOnLimits.replaySeconds)
        let t = date(2000)
        let r97473 = replay.insert(num(7), now: t)
        #expect(r97473)
        let r57100 = replay.insert(num(7), now: date(2050))
        #expect(r57100 == false)
        // the replay set outlives the envelope: 30 s life + 5 s skew is far below 120 s
        #expect(SuperDropPassOnLimits.replaySeconds > Double(SuperDropPassOn.lifetime + SuperDropPassOn.skew))
    }

    // MARK: the ticket

    @Test func theTicketIsOneUseBoundToTheSenderAndTheQuestionAndExpires() {
        var book = SuperDropPassOnTickets()
        let sender = SuperDropID(bytes: [UInt8](repeating: 1, count: 20))!
        let other = SuperDropID(bytes: [UInt8](repeating: 2, count: 20))!
        let digest = [UInt8](repeating: 9, count: 32), otherDigest = [UInt8](repeating: 8, count: 32)
        let t = date(5000)
        let ticket = book.make(sender: sender, digest: digest, now: t, random: [UInt8](repeating: 1, count: 15))
        #expect(ticket == nil)                                    // not 16 random bytes: no ticket
        let t1 = book.make(sender: sender, digest: digest, now: t, random: [UInt8](repeating: 5, count: 16))!
        let r9525 = book.spend(t1, sender: other, digest: digest, now: t)
        #expect(r9525 == false)             // another computer
        let r86343 = book.spend(t1, sender: sender, digest: otherDigest, now: t)
        #expect(r86343 == false)       // another question
        let r48307 = book.spend([UInt8](repeating: 6, count: 16), sender: sender, digest: digest, now: t)
        #expect(r48307 == false)   // a guess
        let r88820 = book.spend(t1, sender: sender, digest: digest, now: date(5001))
        #expect(r88820)            // the right one, once
        let r79548 = book.spend(t1, sender: sender, digest: digest, now: date(5002))
        #expect(r79548 == false)
        let t2 = book.make(sender: sender, digest: digest, now: t, random: [UInt8](repeating: 7, count: 16))!
        let late = book.spend(t2, sender: sender, digest: digest, now: date(5000 + Int(SuperDropPassOnLimits.ticketSeconds) + 1))
        #expect(late == false)
        #expect(book.count == 0)
    }

    @Test func theTicketBookIsBounded() {
        var book = SuperDropPassOnTickets()
        let sender = SuperDropID(bytes: [UInt8](repeating: 1, count: 20))!
        for n in 0..<40 { _ = book.make(sender: sender, digest: [UInt8(n)], now: date(1), random: [UInt8](repeating: UInt8(n), count: 16)) }
        #expect(book.count == SuperDropPassOnLimits.ticketCapacity)
    }

    // MARK: network first

    @Test func theNetworkIsAlwaysTriedFirst() {
        let far = (token: tok(1), steps: 2)
        #expect(SuperDropPassOnRoute.choose(onNetwork: true, passedOn: far, haveKey: true, helpAllowed: true) == .network)
        #expect(SuperDropPassOnRoute.choose(onNetwork: false, passedOn: far, haveKey: true, helpAllowed: true) == .passOn(token: tok(1), steps: 2))
        #expect(SuperDropPassOnRoute.choose(onNetwork: false, passedOn: far, haveKey: false, helpAllowed: true) == .unreachable)
        #expect(SuperDropPassOnRoute.choose(onNetwork: false, passedOn: far, haveKey: true, helpAllowed: false) == .unreachable)
        #expect(SuperDropPassOnRoute.choose(onNetwork: false, passedOn: nil, haveKey: true, helpAllowed: true) == .unreachable)
    }

    // MARK: who is near

    @Test func theWhoIsNearMessageMatchesThePythonBytes() throws {
        let list = try #require(try vectors()["whoIsNear"] as? [[String: Any]])
        let b = [UInt8](repeating: 0, count: 0)
        _ = b
        let named: [String: [UInt8]] = ["a": hex("a0a1a2a3a4a5a6a7a8a9aaab"), "b": hex("b0b1b2b3b4b5b6b7b8b9babb"), "c": hex("c0c1c2c3c4c5c6c7c8c9cacb"), "d": hex("d0d1d2d3d4d5d6d7d8d9dadb")]
        let expected: [String: SuperDropWhoIsNear.Message] = [
            "own-measurements": .init(from: named["b"]!, entries: [
                .init(a: named["b"]!, b: named["a"]!, decimetres: 42, age: 0), .init(a: named["b"]!, b: named["c"]!, decimetres: 87, age: 0)]),
            "with-a-forwarded-entry": .init(from: named["a"]!, entries: [
                .init(a: named["a"]!, b: named["b"]!, decimetres: 42, age: 0), .init(a: named["b"]!, b: named["c"]!, decimetres: 87, age: 1)]),
            "empty": .init(from: named["d"]!, entries: []),
        ]
        for item in list {
            let name = item["name"] as! String
            let bytes = hex(item["message"] as! String)
            let parsed = try #require(SuperDropWhoIsNear.parse(bytes))
            #expect(parsed == expected[name], "\(name)")
            #expect(SuperDropWhoIsNear.encode(parsed) == bytes, "\(name)")
        }
    }

    @Test func aWhoIsNearMessageHoldsNoNameAndIsBounded() {
        let me = tok(1)
        let many = (0..<40).map { SuperDropWhoIsNear.Entry(a: tok(UInt8($0 + 2)), b: tok(UInt8($0 + 50)), decimetres: 10, age: 0) }
        let message = SuperDropWhoIsNear.compose(me: me, measured: (0..<30).map { (token: tok(UInt8($0 + 100)), metres: 3.0) }, learned: many)
        #expect(message.entries.count == SuperDropWhoIsNear.maxEntries)
        let bytes = SuperDropWhoIsNear.encode(message)!
        #expect(bytes.count == SuperDropWhoIsNear.headerBytes + SuperDropWhoIsNear.maxEntries * SuperDropWhoIsNear.entryBytes)
        #expect(bytes.count <= 663)
        // too many entries, a bad token, an age past the limit: not encoded, not parsed
        var tooMany = message
        tooMany.entries.append(many[0])
        #expect(SuperDropWhoIsNear.encode(tooMany) == nil)
        var old = SuperDropWhoIsNear.Message(from: me, entries: [.init(a: me, b: tok(2), decimetres: 5, age: 3)])
        #expect(SuperDropWhoIsNear.encode(old) == nil)
        old.entries[0].age = 2
        #expect(SuperDropWhoIsNear.parse(SuperDropWhoIsNear.encode(old)!) == old)
        #expect(SuperDropWhoIsNear.parse(bytes + [0]) == nil)
        #expect(SuperDropWhoIsNear.parse(Array(bytes.dropLast())) == nil)
    }

    @Test func anEntryThatTravelledThreeStepsIsNotPassedOnAgain() {
        let me = tok(1)
        let learned = [
            SuperDropWhoIsNear.Entry(a: tok(2), b: tok(3), decimetres: 10, age: 0),
            SuperDropWhoIsNear.Entry(a: tok(4), b: tok(5), decimetres: 10, age: 1),
            SuperDropWhoIsNear.Entry(a: tok(6), b: tok(7), decimetres: 10, age: 2),   // would become 3: more than the limit
        ]
        let message = SuperDropWhoIsNear.compose(me: me, measured: [], learned: learned)
        #expect(message.entries.map(\.age) == [1, 2])
        #expect(message.entries.allSatisfy { $0.steps <= SuperDropPassOn.maxSteps })
    }

    @Test func theFarBookNamesTheRelayAndTheStepsAndIgnoresWhatIsHeardDirectly() {
        let a = tok(0xA0), b = tok(0xB0), c = tok(0xC0), d = tok(0xD0)
        var book = SuperDropFarBook()
        let t = date(100)
        // B tells: B-A 4 m (measured by B), B-C 9 m (measured by B)
        book.add(SuperDropWhoIsNear.encode(.init(from: b, entries: [.init(a: b, b: a, decimetres: 40, age: 0), .init(a: b, b: c, decimetres: 90, age: 0)]))!, now: t)
        var far = book.far(now: t, heard: [SuperDropSignal.hex(b)], mine: [SuperDropSignal.hex(a)])
        #expect(far.count == 1)
        #expect(far[0].token == SuperDropSignal.hex(c))
        #expect(far[0].relay == SuperDropSignal.hex(b))
        #expect(far[0].steps == 1)
        #expect(far[0].metres == 9.0)
        // heard directly: not far
        far = book.far(now: t, heard: [SuperDropSignal.hex(b), SuperDropSignal.hex(c)], mine: [SuperDropSignal.hex(a)])
        #expect(far.isEmpty)
        // a second hand entry: B says "C-D 3 m, told on by C one step ago"
        book.add(SuperDropWhoIsNear.encode(.init(from: b, entries: [.init(a: b, b: c, decimetres: 90, age: 0), .init(a: c, b: d, decimetres: 30, age: 1)]))!, now: t)
        far = book.far(now: t, heard: [SuperDropSignal.hex(b)], mine: [SuperDropSignal.hex(a)])
        #expect(far.map(\.token) == [SuperDropSignal.hex(c), SuperDropSignal.hex(d)])
        #expect(far[1].steps == 2)
        // entries expire
        #expect(book.far(now: date(100 + Int(SuperDropWhoIsNear.entrySeconds) + 1), heard: [], mine: []).isEmpty)
        // garbage is counted and keeps nothing
        book.add([1, 2, 3], now: t)
        #expect(book.refused == 1)
    }

    @Test func theFarBookIsBounded() {
        var book = SuperDropFarBook()
        for n in 0..<200 {
            let from = [UInt8](repeating: UInt8(n), count: 12)
            book.add(SuperDropWhoIsNear.encode(.init(from: from, entries: [.init(a: from, b: tok(250), decimetres: 10, age: 0)]))!, now: date(100 + n))
        }
        #expect(book.entries.count == SuperDropWhoIsNear.farCapacity)
    }

    // MARK: the layout

    @Test func aFarComputerLandsWhereTheEdgesSayAndAHandPlacedOneNeverMoves() {
        typealias K = SuperDropPairKeyOf<String>
        // me (0,0); B 4 m away; C 4 m beyond B on the same side (told by B, 8 m from me is NOT measured)
        let pairs: [K: Double] = [K("me", "B"): 4, K("B", "C"): 4]
        let first = SuperDropLayout.arrange(me: "me", ids: ["B", "C"], pairs: pairs, shown: [:], anchors: ["B": 0.0], edgeScales: [K("B", "C"): 0.5])
        let b = first["B"]!, c = first["C"]!
        #expect(abs(b.length - 4) < 0.2)
        #expect(abs(b.distance(to: c) - 4) < 0.2)
        // the far one is where B's edge puts it (a circle round B), the passed-on edge counts but is not drawn from me
        #expect(c.length <= b.length + 4.2)
        // with the first layout shown, a new edge set keeps the shown computers where they are (the Procrustes fit)
        let again = SuperDropLayout.arrange(me: "me", ids: ["B", "C"], pairs: pairs, shown: first, anchors: [:], edgeScales: [K("B", "C"): 0.5])
        #expect(again["B"]!.distance(to: b) < 0.05)
        #expect(again["C"]!.distance(to: c) < 0.05)
    }

    @Test func aWeightedDownEdgeGivesWayToTheDirectOnes() {
        typealias K = SuperDropPairKeyOf<String>
        // a triangle that cannot close: me-B 3, me-C 3, B-C 10 told through two steps; the direct ones win as the passed-on edge's weight falls
        let pairs: [K: Double] = [K("me", "B"): 3, K("me", "C"): 3, K("B", "C"): 10]
        func error(_ scale: Double) -> Double {
            let p = SuperDropLayout.arrange(me: "me", ids: ["B", "C"], pairs: pairs, shown: [:], anchors: [:], edgeScales: [K("B", "C"): scale])
            return abs(p["B"]!.length - 3) + abs(p["C"]!.length - 3)
        }
        #expect(error(0.25) < error(1.0))
        // an empty scale map is the NB13 layout exactly
        let plain = SuperDropLayout.arrange(me: "me", ids: ["B", "C"], pairs: pairs, shown: [:], anchors: [:])
        let one = SuperDropLayout.arrange(me: "me", ids: ["B", "C"], pairs: pairs, shown: [:], anchors: [:], edgeScales: [K("B", "C"): 1.0])
        #expect(plain["B"] == one["B"] && plain["C"] == one["C"])
    }

    @Test func aFarComputerToldByTwoRelaysLandsWhereTheyAgree() {
        typealias K = SuperDropPairKeyOf<String>
        // B is 3 m east of me, D 4 m north; C is told 4 m from B and 3 m from D (only those two edges: either side of the line B-D is right)
        let pairs: [K: Double] = [K("me", "B"): 3, K("me", "D"): 4, K("B", "D"): 5, K("B", "C"): 4, K("D", "C"): 3]
        let scales: [K: Double] = [K("B", "C"): 0.5, K("D", "C"): 0.5]
        let p = SuperDropLayout.arrange(me: "me", ids: ["B", "C", "D"], pairs: pairs, shown: [:], anchors: [:], edgeScales: scales)
        #expect(abs(p["C"]!.distance(to: p["B"]!) - 4) < 0.2)
        #expect(abs(p["C"]!.distance(to: p["D"]!) - 3) < 0.2)
    }
}
