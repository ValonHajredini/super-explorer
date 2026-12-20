import Foundation
import Testing

@testable import SuperExplorerCore

private func id(_ n: UInt8) -> SuperDropID { SuperDropID(bytes: Array(repeating: n, count: 20))! }

private func store(readOnly: Bool = false) -> (SuperDropTrustStore, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb7-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return (SuperDropTrustStore(settings: SettingsStore(userData: root), readOnly: readOnly), root)
}

@Suite("NB7 · the trusted and blocked lists")
struct NB7_SuperDropTrustBookTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func trustKeepsTheFirstDateAndTheNewestName() {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "OFFICE-PC", now: now)
        book.trust(id(1), name: "Office", now: now.addingTimeInterval(500))
        #expect(book.trusted.count == 1)
        #expect(book.trusted[0].since == now)
        #expect(book.trusted[0].name == "Office")
    }

    @Test func aRenameKeepsTheCheckAndShowsTheNewName() {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "OFFICE-PC", now: now)
        let renamed = book.noteName(id(1), name: "Front desk")
        #expect(renamed)
        #expect(book.isTrusted(id(1)))
        #expect(book.trustedEntry(id(1))?.name == "Front desk")
        let same = book.noteName(id(1), name: "Front desk")
        let stranger = book.noteName(id(2), name: "Nobody")  // a stranger's name is never stored
        let empty = book.noteName(id(1), name: "")
        #expect(!same && !stranger && !empty)
    }

    @Test func aComputerIsOnOneListOnly() {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "A", now: now)
        book.block(id(1), name: "A", now: now)
        #expect(!book.isTrusted(id(1)) && book.isBlocked(id(1)))
        book.trust(id(1), name: "A", now: now)
        #expect(book.isTrusted(id(1)) && !book.isBlocked(id(1)))
        book.stopTrusting(id(1))
        #expect(book.trusted.isEmpty && book.blocked.isEmpty)
    }

    @Test func aFileWithDuplicatesAndBadEntriesReadsAsWhatIsSound() throws {
        let good = id(3).string, other = id(4).string
        let json = """
            {"trusted": [{"id": "\(good)", "name": "A", "since": 1}, {"id": "\(good)", "name": "A again", "since": 2}, {"id": "nonsense", "name": "B", "since": 3}, 5],
             "blocked": [{"id": "\(good)", "name": "A", "since": 1}, {"id": "\(other)", "name": "C", "since": 1}]}
            """
        let book = try JSONDecoder().decode(SuperDropTrustBook.self, from: Data(json.utf8))
        #expect(book.trusted.isEmpty)  // on both lists: blocked wins, the safer reading
        #expect(book.blocked.map(\.id) == [id(3), id(4)])
    }

    @Test func aDamagedFileIsTwoEmptyListsAndNeverACrash() throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings/\(SuperDropTrustStore.namespace).json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        for text in ["", "{", "[1,2,3]", "{\"trusted\": 7}", "\u{0}\u{1}garbage", "{\"trusted\": [{\"id\": 5}]}"] {
            try Data(text.utf8).write(to: file)
            let book = store.book()
            #expect(book.trusted.isEmpty, "\(text.debugDescription)")
            #expect(book.blocked.isEmpty, "\(text.debugDescription)")
        }
    }

    @Test func aDamagedFileIsReportedAndKeptBeforeTheAppWritesOverIt() throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings/\(SuperDropTrustStore.namespace).json")
        let copy = root.appendingPathComponent("settings/\(SuperDropTrustStore.damagedCopyNamespace).json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // nothing there: nothing to report
        #expect(!store.read().isDamaged)
        for text in ["", "{", "[1,2,3]", "{\"trusted\": 7}", "\u{0}garbage"] {
            try Data(text.utf8).write(to: file)
            let reading = store.read()
            #expect(reading.isUnreadable && reading.isDamaged, "\(text.debugDescription)")
            #expect(reading.book.trusted.isEmpty && reading.book.blocked.isEmpty)
        }
        // a readable file that lost an entry (a blocked computer with a bad ID) says so too
        let good = id(3).string
        let partly = "{\"trusted\": [{\"id\": \"\(good)\", \"name\": \"A\", \"since\": 1}], \"blocked\": [{\"id\": \"nonsense\", \"name\": \"B\", \"since\": 1}]}"
        try Data(partly.utf8).write(to: file)
        let reading = store.read()
        #expect(!reading.isUnreadable && reading.lostEntries == 1 && reading.isDamaged)
        #expect(reading.book.isTrusted(id(3)))
        // the helper never writes, whatever it finds
        SuperDropTrustStore(settings: SettingsStore(userData: root), readOnly: true).update { $0.block(id(9), name: "X", now: Date()) }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        // the app's first change keeps the damaged file aside, once
        store.update { $0.block(id(4), name: "C", now: Date()) }
        #expect(try String(contentsOf: copy, encoding: .utf8) == partly)
        #expect(!store.read().isDamaged)
        try Data("{".utf8).write(to: file)
        store.update { $0.block(id(5), name: "D", now: Date()) }
        #expect(try String(contentsOf: copy, encoding: .utf8) == partly, "the first evidence stays")
    }

    @Test func namesAreCleanedAndTheListsAreBounded() throws {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "  OFFICE\u{202E}-PC \u{7}", now: Date())
        #expect(book.trusted[0].name == "OFFICE-PC")
        book.noteName(id(1), name: String(repeating: "x", count: 500))
        #expect(book.trusted[0].name.count == SuperDropTrustEntry.maxNameLength)
        let many = (0..<(SuperDropTrustBook.maxEntries + 50)).map { n -> SuperDropTrustEntry in
            var bytes = [UInt8](repeating: 0, count: 20)
            bytes[0] = UInt8(n >> 8)
            bytes[1] = UInt8(n & 255)
            bytes[2] = 1
            return SuperDropTrustEntry(id: SuperDropID(bytes: bytes)!, name: "n", since: Date())
        }
        #expect(SuperDropTrustBook(trusted: many, blocked: []).trusted.count == SuperDropTrustBook.maxEntries)
        #expect(SuperDropTrustBook(trusted: [], blocked: many).blocked.count == SuperDropTrustBook.maxEntries)
    }

    @Test func theStoreWritesAndReadsAndKeepsTheDate() throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        store.update { $0.trust(id(5), name: "OFFICE-PC", now: now) }
        store.update { $0.block(id(6), name: "Noisy", now: now) }
        let again = store.book()
        #expect(again.trusted.map(\.id) == [id(5)] && again.blocked.map(\.id) == [id(6)])
        #expect(again.trusted[0].since == now && again.trusted[0].name == "OFFICE-PC")
    }

    @Test func theHelperReadsWhatTheAppWroteAndNeverWrites() throws {
        let (app, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = SuperDropTrustStore(settings: SettingsStore(userData: root), readOnly: true)
        app.update { $0.block(id(7), name: "X", now: now) }
        #expect(helper.book().isBlocked(id(7)))  // read fresh at every look
        helper.update { $0.unblock(id(7)) }
        helper.update { $0.trust(id(8), name: "Y", now: now) }
        #expect(app.book().isBlocked(id(7)) && !app.book().isTrusted(id(8)))
    }
}

@Suite("NB7 · the same name, another computer")
struct NB7_SuperDropLookalikeTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func book() -> SuperDropTrustBook {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "OFFICE-PC", now: now)
        return book
    }

    @Test func anotherComputerWithTheNameIsAWarning() {
        #expect(book().lookalike(of: id(2), name: "OFFICE-PC")?.id == id(1))
        #expect(book().lookalike(of: id(2), name: "office-pc")?.name == "OFFICE-PC")  // case does not hide it
        #expect(book().lookalike(of: id(2), name: "  OFFICE-PC \u{202E}")?.id == id(1))  // nor white space or a direction trick
    }

    @Test func theTrustedComputerItselfIsNoLookalike() {
        #expect(book().lookalike(of: id(1), name: "OFFICE-PC") == nil)
    }

    @Test func anotherNameIsNone() {
        #expect(book().lookalike(of: id(2), name: "OFFICE-PC 2") == nil)
        #expect(book().lookalike(of: id(2), name: "") == nil)
        #expect(book().lookalike(of: id(2), name: "Anna") == nil)
    }

    @Test func foldingIsTheOneOfTheNameRules() {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "Straße", now: now)
        #expect(book.lookalike(of: id(2), name: "STRASSE") != nil)
        book.trust(id(3), name: "Café", now: now)
        #expect(book.lookalike(of: id(4), name: "Cafe\u{301}") != nil)  // composed or decomposed
    }

    @Test func aBlockedComputerWithTheNameIsStillALookalikeOfTheTrustedOne() {
        var book = book()
        book.block(id(2), name: "OFFICE-PC", now: now)
        #expect(book.lookalike(of: id(2), name: "OFFICE-PC") != nil)
    }
}

@Suite("NB7 · strangers are rate-limited, trusted computers are not")
struct NB7_SuperDropLimitsTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func theFourthQuestionOfOneStrangerWaits() {
        let limits = SuperDropStrangerLimits()
        #expect(limits.admit(id(1), now: t0) == nil)
        #expect(limits.admit(id(1), now: t0.addingTimeInterval(10)) == nil)
        #expect(limits.admit(id(1), now: t0.addingTimeInterval(20)) == nil)
        // the fourth, at 60 s: the first leaves the window at 600 s
        #expect(limits.admit(id(1), now: t0.addingTimeInterval(60)) == 540)
        // another stranger is not touched by it
        #expect(limits.admit(id(2), now: t0.addingTimeInterval(60)) == nil)
    }

    @Test func aRefusedQuestionIsNotCountedAndTheWindowSlides() {
        let limits = SuperDropStrangerLimits()
        for second in [0.0, 1, 2] { #expect(limits.admit(id(1), now: t0.addingTimeInterval(second)) == nil) }
        for second in [100.0, 200, 300] { #expect(limits.admit(id(1), now: t0.addingTimeInterval(second)) != nil) }
        // 601 s on, the first two have left the window (the one at 2 s has not): two more questions fit, the third waits
        #expect(limits.admit(id(1), now: t0.addingTimeInterval(601)) == nil)
        #expect(limits.admit(id(1), now: t0.addingTimeInterval(601.5)) == nil)
        #expect(limits.admit(id(1), now: t0.addingTimeInterval(601.6)) != nil)
    }

    @Test func allStrangersTogetherAreCapped() {
        let limits = SuperDropStrangerLimits()
        for n in 0..<12 { #expect(limits.admit(id(UInt8(10 + n)), now: t0.addingTimeInterval(Double(n))) == nil) }
        #expect(limits.admit(id(99), now: t0.addingTimeInterval(30)) == 570)  // the thirteenth stranger: 600 − 30
    }

    @Test func theWaitIsAtLeastOneSecond() {
        let limits = SuperDropStrangerLimits(perComputer: 1)
        _ = limits.admit(id(1), now: t0)
        #expect(limits.admit(id(1), now: t0.addingTimeInterval(599.9)) == 1)
    }

    @Test func theNumbersAreTheOnesTheRuleBookSays() {
        #expect(SuperDropStrangerLimits.perComputer == 3)
        #expect(SuperDropStrangerLimits.allStrangers == 12)
        #expect(SuperDropStrangerLimits.windowSeconds == 600)
    }
}

@Suite("NB7 · who may ask: blocked first, trusted always, strangers counted")
struct NB7_SuperDropAdmissionTests {
    @Test func blockedIsRefusedBeforeAnythingIsCounted() {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        store.update { $0.block(id(1), name: "X", now: Date()) }
        let limits = SuperDropStrangerLimits(perComputer: 1)
        let admitter = SuperDropAdmitter(store: store, limits: limits)
        for _ in 0..<5 { #expect(admitter.admit(id(1)) == .blocked) }
        // it never used a place of the strangers: an unblocked computer is a stranger with all its questions left
        store.update { $0.unblock(id(1)) }
        #expect(admitter.admit(id(1)) == .show)
    }

    @Test func aTrustedComputerIsNeverLimited() {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        store.update { $0.trust(id(1), name: "OFFICE-PC", now: Date()) }
        let admitter = SuperDropAdmitter(store: store)
        for _ in 0..<50 { #expect(admitter.admit(id(1)) == .show) }
    }

    @Test func aStrangerIsLimitedWithTheClockHandedIn() {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Box(Date(timeIntervalSince1970: 1_800_000_000))
        let admitter = SuperDropAdmitter(store: store, clock: { clock.get })
        for _ in 0..<3 { #expect(admitter.admit(id(1)) == .show) }
        #expect(admitter.admit(id(1)) == .limited(waitSeconds: 600))
        clock.set(clock.get.addingTimeInterval(601))
        #expect(admitter.admit(id(1)) == .show)
    }

    @Test func aReadOnlyStoreStillDecides() {
        let (app, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = SuperDropAdmitter(store: SuperDropTrustStore(settings: SettingsStore(userData: root), readOnly: true))
        app.update { $0.block(id(1), name: "X", now: Date()) }
        #expect(helper.admit(id(1)) == .blocked)
        #expect(helper.admit(id(2)) == .show)
    }
}
