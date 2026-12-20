import Foundation
import Network
import Testing

@testable import SuperExplorerCore

/// What one side of a pairing saw.
final class PairingWatch: Sendable {
    let codes = SyncList<String>()
    let results = SyncList<SuperDropPairingResult>()
}

@Suite("NB7 · a real pairing over loopback TLS (two sessions, the real hello and the real messages)", .serialized)
struct NB7_SuperDropPairingSessionTests {
    func watched(_ h: SessionHarness, verdict: (@Sendable (SuperDropReceiverSession.Question) -> SuperDropReceiverSession.Verdict)? = nil, pairingSeconds: Double = 30)
        -> (receiver: PairingWatch, sessions: SyncList<SuperDropReceiverSession>)
    {
        let receiver = PairingWatch()
        let id = h.receiverID
        h.verdict = verdict
        h.configure = { session in
            session.me = id
            session.pairingSeconds = pairingSeconds
            session.onPairCode = { receiver.codes.add($0) }
            session.onPairResult = { result, _ in receiver.results.add(result) }
        }
        return (receiver, h.sessions)
    }

    func start(_ h: SessionHarness, _ log: SenderLog, sender: SuperDropSenderSession, pairingSeconds: Double = 30) -> PairingWatch {
        let watch = PairingWatch()
        sender.me = h.senderTLS.id
        sender.pairingSeconds = pairingSeconds
        sender.onPairCode = { watch.codes.add($0) }
        sender.onPairResult = { watch.results.add($0) }
        return watch
    }

    @Test func bothSeeTheSameCodeAndBothPressedMakesItTrusted() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let (receiver, _) = watched(h)
        let file = try h.makeFile("a.txt", bytes: 1000)
        let (sender, log) = try h.sender(for: file)
        let mine = start(h, log, sender: sender)
        sender.start()
        #expect(await h.until { mine.codes.count == 1 && receiver.codes.count == 1 })
        #expect(mine.codes.all == receiver.codes.all)
        let digits = mine.codes.all[0].filter(\.isNumber)
        #expect(digits.count == 6 && mine.codes.all[0].contains(" "))
        // one side pressing is not enough
        sender.pairingPress(true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(mine.results.isEmpty && receiver.results.isEmpty)
        h.sessions.all[0].pairingPress(true)
        #expect(await h.until { mine.results.count == 1 && receiver.results.count == 1 })
        #expect(mine.results.all == [.trusted] && receiver.results.all == [.trusted])
        // trust and the file are independent: the question is still there and is answered on its own
        #expect(h.questions.count == 1)
        h.sessions.all[0].accept()
        #expect(await h.until { log.end.get == .done })
        #expect(h.visibleNames == ["a.txt"])
    }

    @Test func theyDontMatchOnOneSideStoresNothingOnEither() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let (receiver, _) = watched(h)
        let file = try h.makeFile("b.txt", bytes: 1000)
        let (sender, log) = try h.sender(for: file)
        let mine = start(h, log, sender: sender)
        sender.start()
        #expect(await h.until { mine.codes.count == 1 && receiver.codes.count == 1 })
        h.sessions.all[0].pairingPress(false)
        #expect(await h.until { mine.results.count == 1 && receiver.results.count == 1 })
        #expect(receiver.results.all == [.rejected(byMe: true)])
        #expect(mine.results.all == [.rejected(byMe: false)])
        // the transfer is a different matter
        h.sessions.all[0].decline()
        #expect(await h.until { log.end.get == .declined })
    }

    @Test func aPairingNobodyFinishesEndsWithNothingAfterItsTime() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let (receiver, _) = watched(h, pairingSeconds: 0.6)
        let file = try h.makeFile("c.txt", bytes: 1000)
        let (sender, log) = try h.sender(for: file)
        let mine = start(h, log, sender: sender, pairingSeconds: 0.6)
        sender.start()
        #expect(await h.until { mine.codes.count == 1 && receiver.codes.count == 1 })
        sender.pairingPress(true)  // only one side presses
        #expect(await h.until({ mine.results.count == 1 && receiver.results.count == 1 }, seconds: 4))
        #expect(mine.results.all == [.timedOut] && receiver.results.all == [.timedOut])
        h.sessions.all[0].decline()
        #expect(await h.until { log.end.get == .declined })
    }

    @Test func aBlockedComputerGetsNoCodeAndNoCard() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let (receiver, _) = watched(h, verdict: { _ in .blocked })
        let file = try h.makeFile("d.txt", bytes: 1000)
        let (sender, log) = try h.sender(for: file)
        let mine = start(h, log, sender: sender)
        sender.start()
        #expect(await h.until { log.end.get != nil })
        #expect(log.end.get == .busy)  // the same words as a busy computer (§14.10)
        try await Task.sleep(for: .milliseconds(300))
        #expect(mine.codes.isEmpty && receiver.codes.isEmpty)
        #expect(mine.results.all.allSatisfy { $0 == .lineEnded } && receiver.results.all.allSatisfy { $0 == .lineEnded })
        #expect(h.allNames.isEmpty)
    }

    @Test func aLimitedStrangerIsToldHowLongToWait() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let (receiver, _) = watched(h, verdict: { _ in .limited(waitSeconds: 540) })
        let file = try h.makeFile("e.txt", bytes: 1000)
        let (sender, log) = try h.sender(for: file)
        let mine = start(h, log, sender: sender)
        sender.start()
        #expect(await h.until { log.end.get != nil })
        #expect(log.end.get == .limited(waitSeconds: 540))
        try await Task.sleep(for: .milliseconds(300))
        #expect(mine.codes.isEmpty && receiver.codes.isEmpty)
    }

    @Test func aComputerThatAlreadyTrustsTheOtherConfirmsItself() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let (receiver, _) = watched(h)
        let inner = h.configure
        h.configure = { session in
            inner?(session)
            session.wantsPairing = { _ in true }  // the receiver does not trust this sender: it asks it to start (§14.4)
        }
        let file = try h.makeFile("f.txt", bytes: 1000)
        let (sender, log) = try h.sender(for: file)
        let mine = start(h, log, sender: sender)
        sender.trustsPeer = true
        sender.onPairCode = { code in
            mine.codes.add(code)
            sender.pairingPress(true)  // what the app's hub does for a computer it trusts already
        }
        sender.start()
        #expect(await h.until { receiver.codes.count == 1 })
        h.sessions.all[0].pairingPress(true)
        #expect(await h.until { mine.results.count == 1 && receiver.results.count == 1 })
        #expect(mine.results.all == [.trusted] && receiver.results.all == [.trusted])
        h.sessions.all[0].decline()
    }

    // MARK: a line that only pairs (node menu ▸ Trust…, §14.6)

    @Test func trustWithoutAFileAsksTheOtherSideAndBothPressed() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let started = SyncList<Bool>()
        let (receiver, _) = watched(h)
        let id = h.receiverID
        h.configure = { session in
            session.me = id
            session.onPairingRequest = { _, _ in .show }
            session.wantsPairing = { _ in true }  // the receiver does not trust it yet, so it also says `pairwant` after its hello: a pairing-only line ignores that
            session.onPairStarted = { alone, _, _ in started.add(alone) }
            session.onPairCode = { receiver.codes.add($0) }
            session.onPairResult = { result, _ in receiver.results.add(result) }
        }
        let mine = PairingWatch()
        let ends = SyncList<SuperDropOutcome>()
        let pairing = SuperDropPairingSession(
            me: h.senderTLS.id, peer: h.receiverID, endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: h.port)!), tls: h.senderTLS,
            helloName: "Sender", os: "mac")
        pairing.onCode = { mine.codes.add($0) }
        pairing.onResult = { mine.results.add($0) }
        pairing.onEnd = { ends.add($0) }
        pairing.start()
        #expect(await h.until { mine.codes.count == 1 && receiver.codes.count == 1 })
        #expect(started.all == [true])  // the receiver knows no file follows
        #expect(mine.codes.all == receiver.codes.all)
        #expect(h.questions.isEmpty)
        pairing.press(true)
        h.sessions.all[0].pairingPress(true)
        #expect(await h.until { mine.results.count == 1 && receiver.results.count == 1 })
        #expect(mine.results.all == [.trusted] && receiver.results.all == [.trusted])
        #expect(await h.until { !ends.isEmpty })
        #expect(ends.all == [.pairingOnly])
    }

    @Test func trustWithoutAFileIsRefusedForABlockedComputer() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let id = h.receiverID
        let codes = SyncList<String>()
        h.configure = { session in
            session.me = id
            session.onPairingRequest = { _, _ in .blocked }
            session.onPairCode = { codes.add($0) }
        }
        let mine = PairingWatch()
        let ends = SyncList<SuperDropOutcome>()
        let pairing = SuperDropPairingSession(
            me: h.senderTLS.id, peer: h.receiverID, endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: h.port)!), tls: h.senderTLS,
            helloName: "Sender", os: "mac")
        pairing.onCode = { mine.codes.add($0) }
        pairing.onEnd = { ends.add($0) }
        pairing.start()
        #expect(await h.until { !ends.isEmpty })
        #expect(ends.all == [.busy])
        #expect(mine.codes.isEmpty && codes.isEmpty)
    }
}
