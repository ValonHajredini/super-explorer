import Foundation
import Testing

@testable import SuperExplorerCore

private func id(_ n: UInt8) -> SuperDropID { SuperDropID(bytes: Array(repeating: n, count: 20))! }
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func tempFolder() -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb11-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

@Suite("NB11 · the computers a menu offers")
struct NB11_MenuListTests {
    private func c(_ n: UInt8, _ name: String, trusted: Bool = false, blocked: Bool = false, away: Bool = false) -> SuperDropMenuList.Candidate {
        .init(id: id(n), name: name, isTrusted: trusted, isBlocked: blocked, lastSeen: away ? now : nil)
    }

    @Test func trustedFirstThenOthersThenGrey() {
        let result = SuperDropMenuList.build([
            c(1, "zoe"), c(2, "Anna"), c(3, "Maya", trusted: true), c(4, "Bob", trusted: true), c(5, "Carl", trusted: true, away: true), c(6, "adam"),
        ])
        #expect(result.entries.map(\.name) == ["Bob", "Maya", "adam", "Anna", "zoe", "Carl"])
        #expect(result.entries.map(\.isTrusted) == [true, true, false, false, false, true])
        #expect(result.entries.map(\.isEnabled) == [true, true, true, true, true, false], "a grey computer is listed and cannot be chosen")
        #expect(result.choosable.count == 5)
        #expect(result.hidden == 0)
    }

    @Test func blockedIsNeverListed() {
        let result = SuperDropMenuList.build([c(1, "Anna"), c(2, "Eve", trusted: true, blocked: true)])
        #expect(result.entries.map(\.name) == ["Anna"])
    }

    @Test func accentsAndCaseDoNotChangeTheOrderAndTheIDBreaksTies() {
        let result = SuperDropMenuList.build([c(9, "Émile"), c(3, "emile"), c(4, "Ezra")])
        #expect(result.entries.map(\.id) == [id(3), id(9), id(4)])
    }

    @Test func theCapAndTheRest() {
        let many = (1...20).map { c(UInt8($0), "pc\(String(format: "%02d", $0))") }
        let menu = SuperDropMenuList.build(many)
        #expect(menu.entries.count == 12 && menu.hidden == 8 && menu.offersOthers)
        let side = SuperDropMenuList.build(many, limit: SuperDropMenuList.sidebarCap)
        #expect(side.entries.count == 8 && side.hidden == 12)
        #expect(side.entries.first?.name == "pc01")
    }

    @Test func nobodyNearby() {
        let none = SuperDropMenuList.build([])
        #expect(none.isEmpty && !none.offersOthers)
        #expect(SuperDropMenuList.build([c(1, "Eve", blocked: true)]).isEmpty, "a list of only blocked computers is empty")
    }

    @Test func theChooseStrip() {
        #expect(SuperDropSendText.chooseStrip(names: ["Report.pdf"]) == "Choose a computer to send “Report.pdf”")
        #expect(SuperDropSendText.chooseStrip(names: ["a", "b", "c"]) == "Choose a computer to send 3 items")
    }
}

@Suite("NB11 · what a selection can send")
struct NB11_SendableTests {
    @Test func filesFoldersAndPackagesYesLinksAndGoneNo() throws {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("a.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        let folder = root.appendingPathComponent("Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let package = root.appendingPathComponent("Thing.app")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let dangling = root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: "/nowhere/at/all")
        let gone = root.appendingPathComponent("gone.txt")
        let secret = root.appendingPathComponent("secret.txt")
        try "x".write(to: secret, atomically: true, encoding: .utf8)
        chmod(secret.path, 0)
        defer { chmod(secret.path, 0o600) }
        let items = SuperDropSendable.items([file, file, folder, package, link, dangling, gone, secret, URL(string: "https://example.com")!])
        #expect(items == [file, folder, package], "a repeat, a link, a dangling link, a gone file, one that cannot be read and a web address are left out")
        #expect(SuperDropSendable.items([]).isEmpty)
    }
}

@Suite("NB11 · the history")
struct NB11_HistoryTests {
    private func entry(_ n: Int, at offset: TimeInterval, _ outcome: SuperDropHistoryEntry.Outcome = .sent, direction: SuperDropHistoryEntry.Direction = .sent, names: [String] = ["Report.pdf"], paths: [String] = []) -> SuperDropHistoryEntry {
        SuperDropHistoryEntry(id: "t\(n)", date: now.addingTimeInterval(offset), direction: direction, outcome: outcome, peerID: id(1).string, peerName: "ANNA-MBP", names: names, size: 2_400_000, paths: paths)
    }

    @Test func theWords() {
        #expect(SuperDropHistoryText.outcome(entry(1, at: 0, .sent)) == "Sent")
        #expect(SuperDropHistoryText.outcome(entry(1, at: 0, .received)) == "Received")
        #expect(SuperDropHistoryText.outcome(entry(1, at: 0, .declined)) == "Declined")
        #expect(SuperDropHistoryText.outcome(entry(1, at: 0, .noAnswer)) == "No answer")
        #expect(SuperDropHistoryText.outcome(entry(1, at: 0, .cancelled)) == "Cancelled")
        var failed = entry(1, at: 0, .failed)
        #expect(SuperDropHistoryText.outcome(failed) == "Failed")
        failed.reason = "Not enough space on OFFICE-PC for 4.8 GB"
        #expect(SuperDropHistoryText.outcome(failed) == "Failed — Not enough space on OFFICE-PC for 4.8 GB")
        #expect(SuperDropHistoryText.what(entry(1, at: 0, names: ["Photos", "a.txt", "b.txt"])) == "Photos and 2 more")
        #expect(SuperDropHistoryText.summary(entry(1, at: 0)).hasPrefix("Report.pdf · "))
        #expect(SuperDropHistoryText.peer(entry(1, at: 0)) == "To ANNA-MBP")
        #expect(SuperDropHistoryText.peer(entry(1, at: 0, direction: .received)) == "From ANNA-MBP")
    }

    @Test func aNameFromAnotherComputerIsOneCleanLine() {
        let hostile = SuperDropHistoryEntry(id: "x", date: now, direction: .received, outcome: .received, peerName: "Evil\n\u{202E}PC", names: ["a\nb"], reason: "line\none")
        #expect(!hostile.peerName.contains("\n") && !hostile.peerName.contains("\u{202E}"))
        #expect(!hostile.names[0].contains("\n") && !(hostile.reason ?? "").contains("\n"))
    }

    @Test func boundedToTheLast100AndOldestDropFirst() {
        var file = SuperDropHistoryFile()
        for n in 0..<130 { file.record(entry(n, at: Double(n))) }
        #expect(file.entries.count == 100)
        #expect(file.entries.first?.id == "t30" && file.entries.last?.id == "t129")
        file.record(entry(129, at: 500, .failed))  // the same transfer again replaces the record
        #expect(file.entries.count == 100 && file.entries.last?.outcome == .failed)
    }

    @Test func aDamagedFileIsEmptyAndADamagedEntryIsDropped() throws {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(userData: root)
        try FileManager.default.createDirectory(at: settings.directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: try settings.fileURL(SuperDropHistoryStore.appNamespace))
        let store = SuperDropHistoryStore(settings: settings, writer: .app)
        #expect(store.merged().isEmpty)
        let good = entry(1, at: 1)
        let json = #"{"entries":[{"id":"","date":1,"direction":"sent","outcome":"sent"},{"id":"bad","date":"x"},"#
            + String(data: try JSONEncoder().encode(good), encoding: .utf8)! + "]}"
        try Data(json.utf8).write(to: try settings.fileURL(SuperDropHistoryStore.appNamespace))
        #expect(store.merged().map(\.id) == ["t1"])
    }

    @Test func theAppAndTheHelperEachWriteTheirOwnFileAndTheListIsMergedByDate() throws {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(userData: root)
        let app = SuperDropHistoryStore(settings: settings, writer: .app)
        let helper = SuperDropHistoryStore(settings: settings, writer: .helper)
        app.record(entry(1, at: 10))
        helper.record(entry(2, at: 20, .received, direction: .received))
        app.record(entry(3, at: 30))
        helper.record(entry(4, at: 5, .received, direction: .received))
        #expect(app.own().entries.map(\.id) == ["t1", "t3"], "the app's file holds only the app's")
        #expect(helper.own().entries.map(\.id) == ["t2", "t4"])
        #expect(app.merged().map(\.id) == ["t3", "t2", "t1", "t4"], "newest first, both files")
        #expect(helper.merged() == app.merged(), "both programs read both")
        #expect(try settings.fileURL(SuperDropHistoryStore.appNamespace) != settings.fileURL(SuperDropHistoryStore.helperNamespace))
        // the same transfer in both files: shown once, the newer record
        let one = SuperDropHistoryStore.merge([entry(7, at: 1, .failed)], [entry(7, at: 2, .received, direction: .received)])
        #expect(one.count == 1 && one[0].outcome == .received)
        // merged is bounded too
        let many = SuperDropHistoryStore.merge((0..<100).map { entry($0, at: Double($0)) }, (100..<160).map { entry($0, at: Double($0)) })
        #expect(many.count == 100 && many.first?.id == "t159" && many.last?.id == "t60")
    }

    @Test func clearHistoryFromTheAppHidesBothFilesAndNeverWritesTheHelpers() throws {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(userData: root)
        let app = SuperDropHistoryStore(settings: settings, writer: .app)
        let helper = SuperDropHistoryStore(settings: settings, writer: .helper)
        app.record(entry(1, at: 0))
        helper.record(entry(2, at: 1, .received, direction: .received))
        helper.clear()
        #expect(app.merged().map(\.id) == ["t1"], "a helper only empties its own file")
        helper.record(entry(2, at: 1, .received, direction: .received))
        let helperFile = try Data(contentsOf: settings.fileURL(SuperDropHistoryStore.helperNamespace))
        app.clear(now: now.addingTimeInterval(10))
        #expect(app.merged().isEmpty, "the person sees an empty list")
        #expect(try Data(contentsOf: settings.fileURL(SuperDropHistoryStore.helperNamespace)) == helperFile, "the app never writes the helper's file")
        // what comes after the clearing shows again, from either program
        helper.record(entry(3, at: 20, .received, direction: .received))
        app.record(entry(4, at: 30))
        #expect(app.merged().map(\.id) == ["t4", "t3"])
        #expect(helper.merged() == app.merged())
    }

    @Test func aHostileDateOrFileNeverReachesTheList() throws {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(userData: root)
        try FileManager.default.createDirectory(at: settings.directory, withIntermediateDirectories: true)
        let good = entry(1, at: 0)
        let encoded = String(data: try JSONEncoder().encode(good), encoding: .utf8)!
        func one(_ date: String) -> String { #"{"id":"h","date":\#(date),"direction":"sent","outcome":"sent"}"# }
        let json = #"{"clearedAt":1e300,"entries":["# + [one("1e300"), one("-1e300"), one("0"), one("99999999999"), encoded].joined(separator: ",") + "]}"
        try Data(json.utf8).write(to: try settings.fileURL(SuperDropHistoryStore.appNamespace))
        let store = SuperDropHistoryStore(settings: settings, writer: .app)
        #expect(store.merged().map(\.id) == ["t1"], "an impossible date drops the entry; an impossible clearedAt is ignored")
        #expect(store.own().clearedAt == nil)
        // a huge size or a deep nest in a list does not trap
        let weird = #"{"entries":[{"id":"w","date":1800000000,"direction":"sent","outcome":"sent","size":9223372036854775807,"names":["a"],"paths":[]}]}"#
        try Data(weird.utf8).write(to: try settings.fileURL(SuperDropHistoryStore.appNamespace))
        #expect(store.merged().count == 1)
        _ = SuperDropHistoryText.summary(store.merged()[0])
    }

    @Test func showInFolderPicksTheFolderOfTheFirstItemThatIsStillThere() {
        let there: Set<String> = ["/Users/x/Downloads/a.txt", "/Users/x/Downloads/Photos", "/Elsewhere/b.txt"]
        let e = entry(1, at: 0, paths: ["/Users/x/Downloads/gone.txt", "/Users/x/Downloads/a.txt", "/Elsewhere/b.txt", "/Users/x/Downloads/Photos", "/Users/x/Downloads/gone2"])
        let plan = SuperDropShowPlan.make(for: e, exists: { there.contains($0) })
        #expect(plan.folder?.path == "/Users/x/Downloads")
        #expect(plan.selected.map(\.path) == ["/Users/x/Downloads/a.txt", "/Users/x/Downloads/Photos"], "only the items in that folder are selected")
        #expect(plan.missing == 2 && plan.isPossible)
        let none = SuperDropShowPlan.make(for: e, exists: { _ in false })
        #expect(none.allGone && !none.isPossible && none.missing == 5)
    }
}
