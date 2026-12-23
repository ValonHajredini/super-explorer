import Foundation
import Testing

@testable import SuperExplorerCore

/// The two conversations when a line breaks after the transfer was accepted (§13.3, §13.4).
@Suite("NB6 · the machines pause, resume and refuse")
struct NB6_SuperDropResumeMachineTests {
    static let offer = SuperDropOffer(id: "0123456789abcdef0123456789abcdef", name: "a.txt", size: 10)
    static let id = offer.id
    static let shape = SuperDropSendMachine.Shape(isFile: [true, true], size: [100, 200])

    private func sending(resumes: Bool) -> SuperDropSendMachine {
        var m = SuperDropSendMachine(offer: Self.offer, helloName: "A", os: "mac")
        m.peerResumes = resumes
        _ = m.handle(.start)
        _ = m.handle(.received(.hello(versions: [1], name: "B", os: "mac")))
        _ = m.handle(.received(.accept(id: Self.id)))
        return m
    }

    @Test func aBrokenLineAfterTheAcceptIsAPauseOnlyWhenBothSpeakResume() {
        var both = sending(resumes: true)
        #expect(both.handle(.connectionClosed) == [.finish(.paused)])
        var old = sending(resumes: false)
        #expect(old.handle(.connectionClosed) == [.finish(.failed(.connectionLost))])
        var silent = sending(resumes: true)
        #expect(silent.handle(.idleTimeout) == [.finish(.paused)])
        // a line that breaks before the accept is "no answer", as before
        var asking = SuperDropSendMachine(offer: Self.offer, helloName: "A", os: "mac")
        asking.peerResumes = true
        _ = asking.handle(.start)
        _ = asking.handle(.received(.hello(versions: [1], name: "B", os: "mac")))
        #expect(asking.handle(.connectionClosed) == [.finish(.noAnswer)])
        // ... unless the transfer is written down: then the answer may have been said, so it is a pause and `resume` finds out (§13.3)
        var written = SuperDropSendMachine(offer: Self.offer, helloName: "A", os: "mac")
        written.peerResumes = true
        written.holdsRecord = true
        _ = written.handle(.start)
        _ = written.handle(.received(.hello(versions: [1], name: "B", os: "mac")))
        #expect(written.handle(.connectionClosed) == [.finish(.paused)])
    }

    @Test func cancelWhilePausedOrSendingEndsItForGood() {
        var m = sending(resumes: true)
        let actions = m.handle(.userCancelled)
        #expect(actions.contains(.finish(.cancelledByUser)))
    }

    private func resuming() -> SuperDropSendMachine {
        var m = SuperDropSendMachine(offer: Self.offer, helloName: "A", os: "mac", resuming: Self.shape)
        m.peerResumes = true
        _ = m.handle(.start)
        #expect(m.handle(.received(.hello(versions: [1], name: "B", os: "mac"))) == [.send(.resume(id: Self.id))])
        return m
    }

    @Test func aResumeAnswersAreChecked() {
        var good = resuming()
        #expect(good.handle(.received(.have(id: Self.id, next: 1, at: 50))) == [.checkChanges(next: 1, at: 50)])
        _ = good.handle(.changesChecked([]))
        #expect(good.phase != .finished)
        // a `have` that makes no sense pauses the transfer, it never resends everything or trusts the number
        var past = resuming()
        #expect(past.handle(.received(.have(id: Self.id, next: 1, at: 201))) == [.finish(.paused)])
        var outside = resuming()
        #expect(outside.handle(.received(.have(id: Self.id, next: 9, at: 0))) == [.finish(.paused)])
        var end = resuming()
        #expect(end.handle(.received(.have(id: Self.id, next: 2, at: 5))) == [.finish(.paused)])
    }

    @Test func theOtherSideForgotOrIsNotThereYet() {
        var forgot = resuming()
        #expect(forgot.handle(.received(.error(code: "unknown", id: Self.id, index: nil))) == [.finish(.peerForgot)])
        var later = resuming()
        #expect(later.handle(.received(.error(code: "later", id: Self.id, index: nil))) == [.finish(.paused)])
        var gone = resuming()
        #expect(gone.handle(.connectionClosed) == [.finish(.paused)])
        var wrong = resuming()
        #expect(wrong.handle(.wrongComputer) == [.finish(.paused)])
        var finished = resuming()
        #expect(finished.handle(.received(.saved(id: Self.id, names: nil))) == [.finish(.done)])
        // a peer that does not speak resume cannot be holding it
        var old = SuperDropSendMachine(offer: Self.offer, helloName: "A", os: "mac", resuming: Self.shape)
        _ = old.handle(.start)
        #expect(old.handle(.received(.hello(versions: [1], name: "B", os: "mac"))) == [.finish(.peerForgot)])
    }

    @Test func theReceiverPausesAfterAcceptAndNotBefore() {
        var m = SuperDropReceiveMachine(helloName: "B", os: "mac", freeBytes: nil)
        m.peerResumes = true
        _ = m.handle(.start)
        _ = m.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
        _ = m.handle(.received(.offer(Self.offer)))
        // still asking: the sender gave up, nothing is held
        var asking = m
        #expect(asking.handle(.connectionClosed) == [.finish(.senderGaveUp)])
        _ = m.handle(.received(.list(id: Self.id, part: 0, entries: [SuperDropEntry(path: "a.txt", size: 10)], last: true)))
        _ = m.handle(.userAccepted)
        #expect(m.phase == .receiving)
        #expect(m.pausesOnLoss)
        var cut = m
        #expect(cut.handle(.connectionClosed) == [.finish(.paused)])
        var quiet = m
        #expect(quiet.handle(.idleTimeout) == [.finish(.paused)])
        // a person's cancel is final, paused or not
        var cancelled = m
        #expect(cancelled.handle(.userCancelled).contains(.finish(.cancelledByUser)))
        // a peer that never said resume: the old rule, the transfer fails and is removed
        var old = SuperDropReceiveMachine(helloName: "B", os: "mac", freeBytes: nil)
        _ = old.handle(.start)
        _ = old.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
        _ = old.handle(.received(.offer(Self.offer)))
        _ = old.handle(.received(.list(id: Self.id, part: 0, entries: [SuperDropEntry(path: "a.txt", size: 10)], last: true)))
        _ = old.handle(.userAccepted)
        #expect(old.handle(.connectionClosed) == [.finish(.failed(.connectionLost))])
    }

    @Test func aRestoredReceiverAnswersHaveAndPausesOnAnythingOutOfOrder() {
        var m = SuperDropReceiveMachine(helloName: "B", os: "mac", freeBytes: nil)
        var list = SuperDropList(offer: Self.offer)
        #expect(list.add(part: 0, entries: [SuperDropEntry(path: "a.txt", size: 10)], last: true) == nil)
        let actions = m.restore(offer: Self.offer, list: list, next: 0, at: 4, filesDone: 0, bytes: 4, skipped: [], expected: 10)
        #expect(actions == [.send(.have(id: Self.id, next: 0, at: 4))])
        // a `file` for another index or another offset than it said is an error and a pause, never a new start
        var wrongIndex = m
        let a = wrongIndex.handle(.received(.file(id: Self.id, index: 1, at: 4)))
        #expect(a.contains(.finish(.paused)))
        var wrongAt = m
        let b = wrongAt.handle(.received(.file(id: Self.id, index: 0, at: 7)))
        #expect(b.contains(.finish(.paused)))
    }

    @Test func theTimeAWaitLastsIsPure() {
        #expect(SuperDropResume.isExpired(contact: Date(timeIntervalSince1970: 0), now: Date(timeIntervalSince1970: SuperDropResume.contactLimit)))
        #expect(!SuperDropResume.isExpired(contact: Date(timeIntervalSince1970: 0), now: Date(timeIntervalSince1970: SuperDropResume.contactLimit - 1)))
    }
}
