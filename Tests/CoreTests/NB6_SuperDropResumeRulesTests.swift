import Foundation
import Testing

@testable import SuperExplorerCore

/// Rule book §13 as tables (`docs/superdrop/samples/resume.json`): the Windows app runs the same ones.
@Suite("NB6 · resume rules (the samples both apps run)")
struct NB6_SuperDropResumeRulesTests {
    private static let ids: [String: SuperDropID] = {
        var table: [String: SuperDropID] = [:]
        for (name, seed) in [("A", UInt8(1)), ("B", UInt8(2))] { table[name] = SuperDropID(bytes: Array(repeating: seed, count: SuperDropID.byteCount)) }
        return table
    }()
    private static let transfer = "0123456789abcdef0123456789abcdef"

    private func held(for peer: SuperDropID) -> SuperDropHeld {
        let offer = SuperDropOffer(id: Self.transfer, name: "a", size: 10)
        let saved = SuperDropSavedList(id: Self.transfer, peer: peer.string, peerName: "A", peerOS: "mac", destination: "/tmp", offer: "", parts: [], created: 0)
        return SuperDropHeld(
            holder: SuperDropHolder(operation: "x", folder: URL(fileURLWithPath: "/tmp/h"), items: URL(fileURLWithPath: "/tmp/h/items")), saved: saved,
            progress: SuperDropProgress(id: Self.transfer, next: 0, at: 0, contact: 0), peer: peer, offer: offer,
            list: SuperDropList(offer: offer), destination: URL(fileURLWithPath: "/tmp"))
    }

    @Test func whoMayResume() throws {
        let doc = try FrameSamples.load("resume.json")
        for row in try #require(doc["who_may_resume"] as? [[String: Any]]) {
            let name = row["name"] as! String
            let book = SuperDropReceiveBook()
            if let owner = row["held_for"] as? String { book.add(held(for: Self.ids[owner]!)) }
            if let owner = row["finished_for"] as? String { book.markFinished(id: Self.transfer, peer: Self.ids[owner]!) }
            if (row["elsewhere"] as? Bool) == true { book.noteElsewhere([Self.transfer]) }
            if (row["unknown_is_later"] as? Bool) == true { book.answerUnknownAsLater() }
            let word: String
            switch book.answer(id: Self.transfer, peer: Self.ids[row["asked_by"] as! String]!) {
            case .proceed: word = "have"
            case .unknown: word = "error unknown"
            case .later: word = "error later"
            case .saved: word = "saved"
            }
            #expect(word == (row["answer"] as! String), "\(name)")
        }
    }

    /// §13.3: a line that breaks before the sender reads the answer. The receiver's reply is the same table as above; the sender turns it into what NB2 shows.
    @Test func aBreakBeforeTheAnswerIsSeen() throws {
        let doc = try FrameSamples.load("resume.json")
        for row in try #require(doc["break_before_the_answer_is_seen"] as? [[String: Any]]) {
            let name = row["name"] as! String
            let book = SuperDropReceiveBook()
            if let owner = row["held_for"] as? String { book.add(held(for: Self.ids[owner]!)) }
            if let owner = row["finished_for"] as? String { book.markFinished(id: Self.transfer, peer: Self.ids[owner]!) }
            if (row["elsewhere"] as? Bool) == true { book.noteElsewhere([Self.transfer]) }
            let reply: SuperDropMessage
            let word: String
            switch book.answer(id: Self.transfer, peer: Self.ids[row["asked_by"] as! String]!) {
            case .proceed: word = "have"; reply = .have(id: Self.transfer, next: 0, at: 0)
            case .unknown: word = "error unknown"; reply = .error(code: "unknown", id: Self.transfer, index: nil)
            case .later: word = "error later"; reply = .error(code: "later", id: Self.transfer, index: nil)
            case .saved: word = "saved"; reply = .saved(id: Self.transfer, names: nil)
            }
            #expect(word == (row["answer"] as! String), "\(name)")
            // the sender: an offer that went out, a line that broke, a resume of a transfer it never saw accepted
            let offer = SuperDropOffer(id: Self.transfer, name: "a", size: 10)
            var machine = SuperDropSendMachine(
                offer: offer, helloName: "A", os: "mac", resuming: .init(isFile: [true], size: [10]), unanswered: true)
            machine.peerResumes = true
            _ = machine.handle(.start)
            _ = machine.handle(.received(.hello(versions: [1], name: "B", os: "mac")))
            _ = machine.handle(.received(reply))
            let shows: String
            switch machine.outcome {
            case .noAnswer: shows = "No answer"
            case .paused: shows = "Paused"
            case .done: shows = "done"
            case nil: shows = machine.phase == .finished ? "?" : "continues"
            default: shows = "other"
            }
            #expect(shows == (row["sender_shows"] as! String), "\(name)")
        }
    }

    @Test func theChangedFileRule() throws {
        let doc = try FrameSamples.load("resume.json")
        func stamp(_ item: [String: Any]) -> SuperDropStamp {
            SuperDropStamp(
                size: (item["size"] as! NSNumber).int64Value, mtimeNs: (item["mtime_ns"] as! NSNumber).int64Value,
                device: (item["device"] as! NSNumber).int64Value, inode: (item["inode"] as! NSNumber).uint64Value)
        }
        for row in try #require(doc["changed_file"] as? [[String: Any]]) {
            let changed = SuperDropChangeRule.changed(listed: stamp(row["listed"] as! [String: Any]), now: stamp(row["now"] as! [String: Any]))
            #expect(changed == (row["changed"] as! Bool), "\(row["name"]!)")
        }
    }

    @Test func theBarAfterAHave() throws {
        let doc = try FrameSamples.load("resume.json")
        for row in try #require(doc["progress_after_have"] as? [[String: Any]]) {
            let sizes = (row["sizes"] as! [NSNumber]).map(\.int64Value)
            let bytes = SuperDropResume.bytesAfterHave(sizes: sizes, next: row["next"] as! Int, at: (row["at"] as! NSNumber).int64Value)
            #expect(bytes == (row["bytes"] as! NSNumber).int64Value, "\(row["name"]!)")
        }
    }

    @Test func theContactLimit() throws {
        let doc = try FrameSamples.load("resume.json")
        for row in try #require(doc["contact_limit"] as? [[String: Any]]) {
            let contact = Date(timeIntervalSince1970: (row["contact"] as! NSNumber).doubleValue)
            let now = Date(timeIntervalSince1970: (row["now"] as! NSNumber).doubleValue)
            let expired = SuperDropResume.isExpired(contact: contact, now: now, limit: (row["limit"] as! NSNumber).doubleValue)
            #expect(expired == (row["expired"] as! Bool), "\(row["name"]!)")
        }
    }

    @Test func theRetryClock() {
        #expect((0..<7).map { SuperDropResume.retryDelay(attempt: $0) } == [5, 10, 20, 40, 60, 60, 60])
        #expect(SuperDropResume.minimumRetrySeconds == 5)
        #expect(SuperDropResume.pingSeconds == 5 && SuperDropResume.deadSeconds == 15)
        #expect(SuperDropResume.contactLimit == 86_400)
    }
}
