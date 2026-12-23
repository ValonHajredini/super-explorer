import CryptoKit
import Foundation
import Network
import Testing

@testable import SuperExplorerCore

private func makeHolder(in folder: URL, ledger: StagingLedger, source: URL, peer: SuperDropID, contact: Date, writeProgress: Bool = true, at: Int64 = 0) throws -> SuperDropHolder {
    let ops = FileOperations(ledger: ledger)
    let holder = try ops.beginReceive(in: folder)
    let manifest = try SuperDropWalker.walk([source])
    let offer = manifest.offer()
    let saved = SuperDropSavedList(
        id: offer.id, peer: peer.string, peerName: "Sender", peerOS: "mac", destination: folder.path,
        offer: String(decoding: SuperDropMessages.encode(.offer(offer)), as: UTF8.self),
        parts: manifest.parts(id: offer.id).map { String(decoding: SuperDropMessages.encode($0), as: UTF8.self) }, created: contact.timeIntervalSince1970)
    #expect(SuperDropResumeFiles.writeList(saved, in: holder.folder))
    if writeProgress {
        #expect(SuperDropResumeFiles.writeProgress(SuperDropProgress(id: offer.id, next: 0, at: at, contact: contact.timeIntervalSince1970), in: holder.folder))
    }
    return holder
}

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb6-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// §13.5: the record of progress and the holder that carries it.
@Suite("NB6 · the resume record and the ledger")
struct NB6_SuperDropRecordTests {
    @Test func theRecordIsWrittenReadAndReplacedWhole() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = SuperDropProgress(id: "0123456789abcdef0123456789abcdef", next: 2, at: 4096, skipped: [1], sizes: [[3, 99]], contact: 1000)
        #expect(SuperDropResumeFiles.writeProgress(first, in: folder))
        #expect(SuperDropResumeFiles.readProgress(in: folder) == first)
        var second = first
        second.next = 5
        second.at = 0
        #expect(SuperDropResumeFiles.writeProgress(second, in: folder))
        #expect(SuperDropResumeFiles.readProgress(in: folder) == second)
        // no half-written leftover beside it
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["resume.json"])
    }

    @Test func aDamagedOrMissingRecordCannotContinue() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(SuperDropResumeFiles.readProgress(in: folder) == nil)
        try Data("{\"version\":1,\"id\":".utf8).write(to: folder.appendingPathComponent("resume.json"))
        #expect(SuperDropResumeFiles.readProgress(in: folder) == nil)
        try Data("not json at all".utf8).write(to: folder.appendingPathComponent("list.json"))
        #expect(SuperDropResumeFiles.readList(in: folder) == nil)
        #expect(!SuperDropResumeFiles.keeps(holder: folder))
        // a record of another version is not read
        var future = SuperDropProgress(id: "0123456789abcdef0123456789abcdef", next: 0, at: 0, contact: 1)
        future.version = 2
        #expect(SuperDropResumeFiles.writeProgress(future, in: folder))
        #expect(SuperDropResumeFiles.readProgress(in: folder) == nil)
    }

    @Test func theLedgerKeepsAPausedHolderAndSweepsWhatIsNotOne() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let downloads = root.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("Report.bin")
        try Data(repeating: 7, count: 5000).write(to: file)
        let ledgerFile = root.appendingPathComponent("ledger.json")
        let peer = SuperDropID(bytes: Array(repeating: 9, count: SuperDropID.byteCount))!
        // the earlier run (process 1111) made three working folders and never finished them
        let before = StagingLedger(file: ledgerFile, processID: 1111, isAlive: { _ in false })
        let paused = try makeHolder(in: downloads, ledger: before, source: file, peer: peer, contact: Date().addingTimeInterval(-3600))
        let tooOld = try makeHolder(in: downloads, ledger: before, source: file, peer: peer, contact: Date().addingTimeInterval(-(SuperDropResume.keepLimit + 60)))
        let noRecord = try makeHolder(in: downloads, ledger: before, source: file, peer: peer, contact: Date(), writeProgress: false)
        let ordinary = try FileOperations(ledger: before).beginReceive(in: downloads)  // a received transfer with no record at all: the NB4 rule
        for holder in [paused, tooOld, noRecord, ordinary] { #expect(FileManager.default.fileExists(atPath: holder.folder.path)) }

        // the next launch
        let now = StagingLedger(file: ledgerFile, processID: 2222, isAlive: { _ in false })
        let book = SuperDropReceiveBook()
        let result = book.recover(ledger: now)
        #expect(result.recovered.map(\.holder.folder.lastPathComponent) == [paused.folder.lastPathComponent])
        #expect(FileManager.default.fileExists(atPath: paused.folder.path))
        for gone in [tooOld, noRecord, ordinary] { #expect(!FileManager.default.fileExists(atPath: gone.folder.path)) }
        #expect(book.all.count == 1)
        #expect(book.held(id: result.recovered[0].saved.id)?.peer == peer)

        // and the one after that still finds it: the entry was taken over, not forgotten
        let later = StagingLedger(file: ledgerFile, processID: 3333, isAlive: { _ in false })
        let again = SuperDropReceiveBook().recover(ledger: later)
        #expect(again.recovered.count == 1)
    }

    @Test func aFileIsNeverKeptPastItsAgreedSize() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("a.bin")
        try Data(repeating: 1, count: 1000).write(to: file)
        let manifest = try SuperDropWalker.walk([file])
        var list = SuperDropList(offer: manifest.offer())
        for (number, part) in manifest.parts(id: manifest.offer().id).enumerated() {
            _ = number
            guard case .list(_, let index, let entries, let last) = part else { continue }
            #expect(list.add(part: index, entries: entries, last: last) == nil)
        }
        let items = root.appendingPathComponent("items")
        try FileManager.default.createDirectory(at: items, withIntermediateDirectories: true)
        // the disk holds 5,000 bytes of a 1,000-byte file; the record claims 9,000
        try Data(repeating: 2, count: 5000).write(to: items.appendingPathComponent("a.bin"))
        let progress = SuperDropProgress(id: manifest.offer().id, next: 0, at: 9000, contact: 1)
        let reconciled = SuperDropResumeFiles.reconcile(list: list, progress: progress, items: items)
        #expect(reconciled.at == 1000 && reconciled.next == 0)
        // the disk holds less than the record says: the disk wins
        try Data(repeating: 2, count: 300).write(to: items.appendingPathComponent("a.bin"))
        #expect(SuperDropResumeFiles.reconcile(list: list, progress: progress, items: items).at == 300)
        // a file the record calls whole that is not there starts again
        try FileManager.default.removeItem(at: items.appendingPathComponent("a.bin"))
        let whole = SuperDropProgress(id: manifest.offer().id, next: 1, at: 0, contact: 1)
        let redone = SuperDropResumeFiles.reconcile(list: list, progress: whole, items: items)
        #expect(redone.next == 0 && redone.at == 0 && redone.filesDone == 0)
    }
}

/// Two real computers on loopback whose line is cut mid-file and comes back (§13).
@Suite("NB6 · a cut line continues where it stopped (loopback TLS)", .serialized)
struct NB6_SuperDropResumeSessionTests {
    private func outgoingFiles(_ h: SessionHarness) -> SuperDropOutgoingFiles { SuperDropOutgoingFiles(folder: h.folder.appendingPathComponent("outgoing")) }

    /// A sender for `files`; `record` makes it a resume. `tls` lets a test be another computer.
    private func sender(
        _ h: SessionHarness, files: [URL], record: SuperDropOutgoingRecord? = nil, outgoing: SuperDropOutgoingFiles, tls: SuperDropTLS? = nil, throttle: Int = 0, pieceBytes: Int = 100_000
    ) throws -> (SuperDropSenderSession, SenderLog) {
        let manifest: SuperDropManifest
        let offer: SuperDropOffer
        if let record, let restored = record.restore() {
            (manifest, offer) = restored
        } else {
            manifest = try SuperDropWalker.walk(files)
            offer = manifest.offer()
        }
        let session = SuperDropSenderSession(
            manifest: manifest, offer: offer, peer: h.receiverID, endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: h.port)!), tls: tls ?? h.senderTLS,
            helloName: "Sender", os: "mac", pieceBytes: pieceBytes, throttleMilliseconds: throttle, resuming: record, outgoing: outgoing, peerName: "Receiver")
        let log = SenderLog()
        session.onPhase = { log.phases.add($0) }
        session.onBytes = { log.bytes.set($0) }
        session.onEnd = { log.end.set($0) }
        return (session, log)
    }

    private func bigFile(_ h: SessionHarness, _ name: String, bytes: Int, seed: UInt8 = 0) throws -> URL {
        let url = h.source.appendingPathComponent(name)
        var data = Data(count: bytes)
        for index in stride(from: 0, to: bytes, by: 97) { data[index] = UInt8(truncatingIfNeeded: index / 7) &+ seed }
        try data.write(to: url)
        return url
    }

    @Test func aCutLinePausesBothSidesAndContinuesWithoutANewQuestion() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let outgoing = outgoingFiles(h)
        let file = try bigFile(h, "Report.bin", bytes: 6_000_000)
        let (first, log) = try sender(h, files: [file], outgoing: outgoing, throttle: 10)
        first.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until { h.receivedBytes.get > 1_500_000 })
        first.cutLine()
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 20))
        #expect(log.end.get == .paused)
        #expect(h.receiverEnds.all == [.paused])
        // nothing that arrived is removed, and nothing shows under the real name yet
        #expect(h.visibleNames.isEmpty)
        let id = try #require(first.currentRecord()?.id)
        let held = try #require(h.book?.held(id: id))
        #expect(SuperDropResumeFiles.keeps(holder: held.holder.folder))
        let atCut = log.bytes.get
        #expect(atCut > 1_500_000 && atCut < 6_000_000)

        // the same computer comes back: a new line, no new question
        let record = try #require(outgoing.load(id: id))
        let (second, again) = try sender(h, files: [file], record: record, outgoing: outgoing)
        let firstProgress = Box<Int64>(Int64.max)
        second.onBytes = { firstProgress.set(min(firstProgress.get, $0)); again.bytes.set($0) }
        second.start()
        #expect(await h.until({ again.end.get != nil && h.receiverEnds.count == 2 }, seconds: 40))
        #expect(again.end.get == .done)
        #expect(h.questions.count == 1)
        #expect(h.receiverEnds.all == [.paused, .done])
        // the bar never went back to the start: what the receiver held counted as sent
        #expect(firstProgress.get > 1_000_000)
        #expect(try Data(contentsOf: h.downloads.appendingPathComponent("Report.bin")) == Data(contentsOf: file))
        #expect(h.allNames == ["Report.bin"])
        #expect(h.book?.held(id: id) == nil)
    }

    @Test func onlyTheSameComputerMayContinueAndAnImpostorWritesNothing() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let outgoing = outgoingFiles(h)
        let file = try bigFile(h, "Secret.bin", bytes: 4_000_000)
        let (first, log) = try sender(h, files: [file], outgoing: outgoing, throttle: 10)
        first.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until { h.receivedBytes.get > 800_000 })
        first.cutLine()
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 20))
        let id = try #require(first.currentRecord()?.id)
        let held = try #require(h.book?.held(id: id))
        func holderBytes() -> Int64 {
            let item = held.holder.items.appendingPathComponent("Secret.bin")
            return Int64((try? FileManager.default.attributesOfItem(atPath: item.path)[.size] as? Int) ?? -1)
        }
        let before = holderBytes()
        let tlsOfAnother = try SuperDropTLS(key: P256.Signing.PrivateKey())
        let record = try #require(outgoing.load(id: id))
        let (impostor, impostorLog) = try sender(h, files: [file], record: record, outgoing: outgoingFiles(h), tls: tlsOfAnother)
        impostor.start()
        #expect(await h.until({ impostorLog.end.get != nil && h.receiverEnds.count == 2 }, seconds: 20))
        #expect(impostorLog.end.get != .done)
        #expect(h.receiverEnds.all.last == .notOurs)
        #expect(holderBytes() == before)
        #expect(h.visibleNames.isEmpty)
        // the real owner still can
        let (owner, ownerLog) = try sender(h, files: [file], record: record, outgoing: outgoing)
        owner.start()
        #expect(await h.until({ ownerLog.end.get != nil }, seconds: 40))
        #expect(ownerLog.end.get == .done)
        #expect(try Data(contentsOf: h.downloads.appendingPathComponent("Secret.bin")) == Data(contentsOf: file))
    }

    @Test func aTransferTheReceiverForgotIsSaidSoAndNothingIsSent() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let outgoing = outgoingFiles(h)
        let file = try bigFile(h, "x.bin", bytes: 3_000_000)
        let (first, log) = try sender(h, files: [file], outgoing: outgoing, throttle: 10)
        first.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until { h.receivedBytes.get > 600_000 })
        first.cutLine()
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 20))
        let id = try #require(first.currentRecord()?.id)
        h.book?.remove(id: id)  // the person pressed Remove on the receiving side
        let record = try #require(outgoing.load(id: id))
        let (again, againLog) = try sender(h, files: [file], record: record, outgoing: outgoing)
        again.start()
        #expect(await h.until({ againLog.end.get != nil }, seconds: 20))
        #expect(againLog.end.get == .peerForgot)
        #expect(h.visibleNames.isEmpty)
    }

    @Test func aChangedFileStartsOverAndTheOthersDoNot() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let outgoing = outgoingFiles(h)
        let folder = h.source.appendingPathComponent("Set")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let a = folder.appendingPathComponent("a.bin")
        let b = folder.appendingPathComponent("b.bin")
        let c = folder.appendingPathComponent("c.bin")
        for (url, seed) in [(a, UInt8(1)), (b, UInt8(2)), (c, UInt8(3))] {
            var data = Data(count: 1_500_000)
            for index in stride(from: 0, to: data.count, by: 89) { data[index] = UInt8(truncatingIfNeeded: index / 11) &+ seed }
            try data.write(to: url)
        }
        let (first, log) = try sender(h, files: [folder], outgoing: outgoing, throttle: 10)
        first.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        // a is whole, b is in progress
        #expect(await h.until { h.receivedBytes.get > 2_000_000 })
        first.cutLine()
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 20))
        let id = try #require(first.currentRecord()?.id)
        // b changed while the line was away: another size
        var changed = Data(count: 1_800_000)
        for index in stride(from: 0, to: changed.count, by: 83) { changed[index] = UInt8(truncatingIfNeeded: index / 5) &+ 99 }
        try changed.write(to: b)
        let record = try #require(outgoing.load(id: id))
        let (again, againLog) = try sender(h, files: [folder], record: record, outgoing: outgoing)
        again.start()
        #expect(await h.until({ againLog.end.get != nil && h.receiverEnds.count == 2 }, seconds: 40))
        #expect(againLog.end.get == .done)
        let landed = h.downloads.appendingPathComponent("Set")
        #expect(try Data(contentsOf: landed.appendingPathComponent("a.bin")) == Data(contentsOf: a))
        #expect(try Data(contentsOf: landed.appendingPathComponent("b.bin")) == changed)
        #expect(try Data(contentsOf: landed.appendingPathComponent("c.bin")) == Data(contentsOf: c))
        #expect(h.questions.count == 1)
    }

    /// The sender's queue is held while `body` runs, then a cut is the first thing it does: whatever the receiver sent meanwhile is never read.
    private func blindSender(_ session: SuperDropSenderSession, while body: () async -> Void) async {
        let gate = DispatchSemaphore(value: 0)
        session.queue.async { gate.wait() }
        session.cutLine()
        await body()
        gate.signal()
    }

    @Test func aLineCutRightAfterAcceptStillContinuesWithoutANewQuestion() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let outgoing = outgoingFiles(h)
        let file = try bigFile(h, "Report.bin", bytes: 1_200_000)
        let (first, log) = try sender(h, files: [file], outgoing: outgoing)
        first.start()
        #expect(await h.until { h.questions.count == 1 })
        let id = h.questions.all[0].offer.id
        // the receiver says yes; the sender's line is gone before it reads the word
        await blindSender(first) {
            h.sessions.all[0].accept()
            #expect(await h.until { h.book?.held(id: id) != nil })
        }
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 20))
        #expect(log.end.get == .paused)  // not "No answer": it cannot know
        #expect(h.receiverEnds.all == [.paused])
        let record = try #require(outgoing.load(id: id))
        #expect(record.unanswered == true)
        let (second, again) = try sender(h, files: [file], record: record, outgoing: outgoing)
        second.start()
        #expect(await h.until({ again.end.get != nil && h.receiverEnds.count == 2 }, seconds: 20))
        #expect(again.end.get == .done)
        #expect(h.questions.count == 1)
        #expect(try Data(contentsOf: h.downloads.appendingPathComponent("Report.bin")) == Data(contentsOf: file))
        #expect(h.book?.held(id: id) == nil)
    }

    @Test func aLineCutBeforeAnyAnswerEndsAsNoAnswerAndTheReceiverKeepsNothing() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let outgoing = outgoingFiles(h)
        let file = try bigFile(h, "Report.bin", bytes: 400_000)
        let (first, log) = try sender(h, files: [file], outgoing: outgoing)
        first.start()
        #expect(await h.until { h.questions.count == 1 })
        let id = h.questions.all[0].offer.id
        first.cutLine()  // nobody answered: the question dies with its line (NB2)
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 20))
        #expect(log.end.get == .paused)
        #expect(h.receiverEnds.all == [.senderGaveUp])
        #expect(h.book?.held(id: id) == nil)
        // it asks again, and hears what a transfer the receiver never held gets: unknown, which for this one is "no answer"
        let record = try #require(outgoing.load(id: id))
        let (second, again) = try sender(h, files: [file], record: record, outgoing: outgoing)
        second.start()
        #expect(await h.until({ again.end.get != nil && h.receiverEnds.count == 2 }, seconds: 20))
        #expect(again.end.get == .noAnswer)
        #expect(h.receiverEnds.all.last == .notOurs)
        #expect(h.questions.count == 1)  // no second question
        #expect(h.visibleNames.isEmpty)
    }

    @Test func aDeclineTheSenderNeverReadIsNoAnswerToo() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        h.book = SuperDropReceiveBook()
        let outgoing = outgoingFiles(h)
        let file = try bigFile(h, "Report.bin", bytes: 400_000)
        let (first, log) = try sender(h, files: [file], outgoing: outgoing)
        first.start()
        #expect(await h.until { h.questions.count == 1 })
        let id = h.questions.all[0].offer.id
        await blindSender(first) {
            h.sessions.all[0].decline()
            #expect(await h.until { h.receiverEnds.count == 1 })
        }
        #expect(await h.until({ log.end.get != nil }, seconds: 20))
        #expect(log.end.get == .paused)
        let record = try #require(outgoing.load(id: id))
        let (second, again) = try sender(h, files: [file], record: record, outgoing: outgoing)
        second.start()
        #expect(await h.until({ again.end.get != nil }, seconds: 20))
        #expect(again.end.get == .noAnswer)  // the same answer for "declined" and "never asked": nothing says which
        #expect(h.questions.count == 1)
        #expect(h.visibleNames.isEmpty)
    }
}
