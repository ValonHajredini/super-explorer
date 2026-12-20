import Foundation
import Testing

@testable import SuperExplorerCore

private func hex(_ text: String) -> [UInt8] { SuperDropHex.decode(text)! }
private func id(_ bytes: [UInt8]) -> SuperDropID { SuperDropID(bytes: bytes)! }

@Suite("NB7 · the code, the commitment and the messages (the samples both apps run)")
struct NB7_SuperDropPairingVectorTests {
    @Test func everyCodeVector() throws {
        let doc = try FrameSamples.load("pairing.json")
        let list = try #require(doc["codes"] as? [[String: Any]])
        #expect(list.count >= 6)
        for item in list {
            let name = item["name"] as! String
            let a = id(hex(item["initiatorIDHex"] as! String)), b = id(hex(item["responderIDHex"] as! String))
            #expect(a.string == (item["initiatorID"] as! String), "\(name)")
            let ni = hex(item["nonceInitiator"] as! String), nr = hex(item["nonceResponder"] as! String)
            #expect(SuperDropHex.encode(SuperDropPairCode.commitment(initiator: a, responder: b, nonce: ni)) == (item["commitment"] as! String), "\(name)")
            let value = SuperDropPairCode.code(initiator: a, responder: b, nonceInitiator: ni, nonceResponder: nr)
            #expect(Int(value) == (item["code"] as! Int), "\(name)")
            #expect(SuperDropPairCode.display(value) == (item["display"] as! String), "\(name)")
        }
    }

    @Test func leadingZerosAreWrittenOut() throws {
        #expect(SuperDropPairCode.display(5) == "000 005")
        #expect(SuperDropPairCode.display(100_002) == "100 002")
        #expect(SuperDropPairCode.display(999_995) == "999 995")
        #expect(SuperDropPairCode.display(0) == "000 000")
    }

    @Test func theOrderOfTheIDsAndOfTheNoncesMatters() throws {
        let doc = try FrameSamples.load("pairing.json")
        let list = try #require(doc["codes"] as? [[String: Any]])
        let displays = Set(list.prefix(3).map { $0["display"] as! String })
        #expect(displays.count == 3)  // swapped roles and swapped nonces are other codes
    }

    @Test func everyOpeningVector() throws {
        let doc = try FrameSamples.load("pairing.json")
        for item in try #require(doc["openings"] as? [[String: Any]]) {
            let a = id(hex(item["initiatorIDHex"] as! String)), b = id(hex(item["responderIDHex"] as! String))
            let rebuilt = SuperDropPairCode.commitment(initiator: a, responder: b, nonce: hex(item["nonce"] as! String))
            #expect((SuperDropHex.encode(rebuilt) == (item["commitment"] as! String)) == (item["opens"] as! Bool), "\(item["name"]!)")
        }
    }

    @Test func everyMessageVector() throws {
        let doc = try FrameSamples.load("pairing.json")
        for item in try #require(doc["messages"] as? [[String: Any]]) {
            let data = try JSONSerialization.data(withJSONObject: item["json"]!)
            let valid = item["valid"] as! Bool
            switch SuperDropMessages.decode(data) {
            case .success(let message):
                #expect(valid, "\(item["name"]!) must be refused")
                // what we write is what the samples say (member order is ours; the content is the rule)
                let again = try JSONSerialization.jsonObject(with: SuperDropMessages.encode(message)) as! [String: Any]
                #expect(NSDictionary(dictionary: again) == NSDictionary(dictionary: item["json"] as! [String: Any]), "\(item["name"]!)")
            case .failure: #expect(!valid, "\(item["name"]!) must be taken")
            }
        }
    }

    @Test func everyNameVector() throws {
        let doc = try FrameSamples.load("pairing.json")
        for item in try #require(doc["names"] as? [[String: Any]]) {
            let a = item["a"] as! String, b = item["b"] as! String
            #expect(SuperDropNameRules.collisionKey(a).unicodeScalars.map(\.value) == (item["keyA"] as! String).unicodeScalars.map(\.value), "\(a)")
            #expect(SuperDropNameRules.collisionKey(b).unicodeScalars.map(\.value) == (item["keyB"] as! String).unicodeScalars.map(\.value), "\(b)")
            #expect((SuperDropTrustBook.nameKey(a) == SuperDropTrustBook.nameKey(b)) == (item["same"] as! Bool), "\(a) / \(b)")
        }
    }

    @Test func theHelloSaysItSpeaksPairing() throws {
        let plain = SuperDropMessages.encode(.hello(versions: [1], name: "A", os: "mac"))
        let pairing = SuperDropMessages.encode(.hello(versions: [1], name: "A", os: "mac"), pair: true)
        #expect(!SuperDropMessages.helloAdvertisesPairing(plain))
        #expect(SuperDropMessages.helloAdvertisesPairing(pairing))
    }
}

@Suite("NB7 · the pairing machine (commitment, both pressed, timeouts)")
struct NB7_SuperDropPairingMachineTests {
    let a = id(Array(repeating: 1, count: 20)), b = id(Array(repeating: 2, count: 20))
    let ni = [UInt8](repeating: 7, count: 32), nr = [UInt8](repeating: 9, count: 32)

    func pair() -> (SuperDropPairingMachine, SuperDropPairingMachine) {
        (SuperDropPairingMachine(role: .initiator, me: a, peer: b, nonce: ni), SuperDropPairingMachine(role: .responder, me: b, peer: a, nonce: nr))
    }

    /// Runs the first three messages and returns both machines at `comparing` and the code each shows.
    func compare() -> (SuperDropPairingMachine, SuperDropPairingMachine, String, String) {
        var (i, r) = pair()
        guard case .send(let commit) = i.handle(.start(alone: false)).first! else { fatalError() }
        guard case .send(let nonce) = r.handle(.received(commit)).first! else { fatalError() }
        let afterNonce = i.handle(.received(nonce))
        guard case .send(let open) = afterNonce[0], case .showCode(let codeI) = afterNonce[1] else { fatalError() }
        guard case .showCode(let codeR) = r.handle(.received(open)).first! else { fatalError() }
        return (i, r, codeI, codeR)
    }

    @Test func bothSidesShowTheSameCodeTheMathsSays() {
        let (_, _, codeI, codeR) = compare()
        #expect(codeI == codeR)
        let expected = SuperDropPairCode.display(SuperDropPairCode.code(initiator: a, responder: b, nonceInitiator: ni, nonceResponder: nr))
        #expect(codeI == expected)
    }

    @Test func aCommitmentThatDoesNotOpenClosesTheLine() {
        var (i, r) = pair()
        guard case .send(let commit) = i.handle(.start(alone: false)).first! else { return }
        _ = r.handle(.received(commit))
        let wrong = [UInt8](repeating: 8, count: 32)  // not the nonce that was committed to
        let actions = r.handle(.received(.pairOpen(nonce: SuperDropHex.encode(wrong))))
        #expect(actions == [.finish(.failed)])
        #expect(r.code == nil)
    }

    @Test func aShortOrBadNonceIsRefused() {
        var (i, r) = pair()
        guard case .send(let commit) = i.handle(.start(alone: false)).first! else { return }
        _ = r.handle(.received(commit))
        #expect(r.handle(.received(.pairOpen(nonce: "abcd"))) == [.finish(.failed)])
        var (i2, _) = pair()
        _ = i2.handle(.start(alone: false))
        #expect(i2.handle(.received(.pairNonce(nonce: "zz"))) == [.finish(.failed)])
    }

    @Test func theWireOrderIsCommitThenOtherNonceThenOpening() {
        var (i, r) = pair()
        // the initiator says nothing but the commitment until the responder's nonce is in
        let start = i.handle(.start(alone: false))
        #expect(start.count == 1)
        guard case .send(.pair(let commit, _)) = start[0] else { Issue.record("the first message is the commitment"); return }
        #expect(i.code == nil)
        // the responder answers with its nonce only to a commitment, and opens nothing of its own
        let answer = r.handle(.received(.pair(commit: commit, alone: false)))
        #expect(answer.count == 1)
        guard case .send(.pairNonce(let n)) = answer[0] else { Issue.record("the answer is the responder's nonce"); return }
        #expect(r.code == nil)
        // only now does the initiator open, and the code shows after the opening is sent
        let open = i.handle(.received(.pairNonce(nonce: n)))
        guard case .send(.pairOpen) = open[0], case .showCode = open[1] else { Issue.record("open, then the code"); return }
        // an opening that comes before the commitment, or a nonce before a start, is out of turn
        var (_, r2) = pair()
        #expect(r2.handle(.received(.pairOpen(nonce: SuperDropHex.encode(ni)))) == [.finish(.failed)])
    }

    @Test func aNonceHandedBackIsAReflectionAndFails() {
        var (i, _) = pair()
        _ = i.handle(.start(alone: false))
        #expect(i.handle(.received(.pairNonce(nonce: SuperDropHex.encode(ni)))) == [.finish(.failed)])  // the initiator's own nonce
        #expect(i.code == nil)
    }

    @Test func aRepeatedMessageIsAFailure() {
        var (i, r) = pair()
        guard case .send(let commit) = i.handle(.start(alone: false)).first! else { return }
        _ = r.handle(.received(commit))
        #expect(r.handle(.received(commit)) == [.finish(.failed)])  // a second commitment
        var (i2, _) = pair()
        _ = i2.handle(.start(alone: false))
        _ = i2.handle(.received(.pairNonce(nonce: SuperDropHex.encode(nr))))
        #expect(i2.handle(.received(.pairNonce(nonce: SuperDropHex.encode(nr)))) == [.finish(.failed)])  // a replayed nonce
    }

    @Test func aMessageFromTheWrongSideIsAFailure() {
        var (i, r) = pair()
        // the initiator never takes a commitment, the responder never takes a nonce
        #expect(i.handle(.received(.pair(commit: String(repeating: "a", count: 64), alone: false))) == [.finish(.failed)])
        #expect(r.handle(.received(.pairNonce(nonce: SuperDropHex.encode(nr)))) == [.finish(.failed)])
    }

    @Test func aPressBeforeThereIsACodeDoesNothing() {
        var (i, _) = pair()
        _ = i.handle(.start(alone: false))
        #expect(i.handle(.press(true)).isEmpty)
        #expect(i.myPress == nil)
    }

    @Test func aMatchBeforeTheCodeIsAFailure() {
        var (i, _) = pair()
        _ = i.handle(.start(alone: false))
        #expect(i.handle(.received(.pairMatch(ok: true))) == [.finish(.failed)])
    }

    @Test func trustedOnlyWhenBothPressed() {
        var (i, r, _, _) = compare()
        // I press: nothing is trusted yet
        let mine = i.handle(.press(true))
        #expect(mine == [.send(.pairMatch(ok: true))])
        #expect(i.result == nil)
        // their confirmation arrives: now it is
        #expect(i.handle(.received(.pairMatch(ok: true))) == [.finish(.trusted)])
        // the other side, in the other order
        #expect(r.handle(.received(.pairMatch(ok: true))).isEmpty)
        #expect(r.result == nil)
        #expect(r.handle(.press(true)) == [.send(.pairMatch(ok: true)), .finish(.trusted)])
    }

    @Test func oneSidePressingTwiceOrTheOtherTwiceChangesNothing() {
        var (i, _, _, _) = compare()
        _ = i.handle(.press(true))
        #expect(i.handle(.press(false)).isEmpty)  // the answer is given once
        #expect(i.handle(.received(.pairMatch(ok: true))) == [.finish(.trusted)])
        var (j, _, _, _) = compare()
        _ = j.handle(.received(.pairMatch(ok: true)))
        #expect(j.handle(.received(.pairMatch(ok: true))) == [.finish(.failed)])
    }

    @Test func theyDontMatchFromMeStoresNothing() {
        var (i, _, _, _) = compare()
        #expect(i.handle(.press(false)) == [.send(.pairMatch(ok: false)), .finish(.rejected(byMe: true))])
        #expect(i.result == .rejected(byMe: true))
    }

    @Test func theyDontMatchFromThemStoresNothing() {
        var (i, _, _, _) = compare()
        _ = i.handle(.press(true))
        #expect(i.handle(.received(.pairMatch(ok: false))) == [.finish(.rejected(byMe: false))])
    }

    @Test func aTimeoutEndsItWithNothing() {
        var (i, _, _, _) = compare()
        _ = i.handle(.press(true))
        #expect(i.handle(.timeout) == [.finish(.timedOut)])
        #expect(i.handle(.received(.pairMatch(ok: true))).isEmpty)  // nothing after the end
    }

    @Test func theEngineTimesOutAfterTheSecondsItWasGiven() async throws {
        let queue = DispatchQueue(label: "nb7.engine")
        let results = SyncList<SuperDropPairingResult>()
        let engine = SuperDropPairingEngine(role: .initiator, me: a, peer: b, queue: queue, timeoutSeconds: 0.5) { _ in }
        engine.onResult = { results.add($0) }
        queue.sync { engine.start(alone: false) }
        #expect(results.isEmpty)  // not at once: it waits the seconds it was given (no wall-clock race: only polling for the end)
        for _ in 0..<100 where results.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(results.all == [.timedOut])
    }

    @Test func aLineThatEndsBeforeAResultSaysSoOnce() {
        let queue = DispatchQueue(label: "nb7.engine2")
        let results = SyncList<SuperDropPairingResult>()
        let engine = SuperDropPairingEngine(role: .initiator, me: a, peer: b, queue: queue) { _ in }
        engine.onResult = { results.add($0) }
        queue.sync {
            engine.start(alone: false)
            engine.cancel()
            engine.cancel()
        }
        #expect(results.all == [.lineEnded])
    }
}
