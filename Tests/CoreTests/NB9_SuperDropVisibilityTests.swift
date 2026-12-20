import Foundation
import Testing

@testable import SuperExplorerCore

private func id(_ n: UInt8) -> SuperDropID { SuperDropID(bytes: Array(repeating: n, count: 20))! }
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func tempFolder() -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb9-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func hello(_ n: UInt8, name: String = "OFFICE-PC", _ vis: SuperDropWireVisibility = .everyone) -> SuperDropHello {
    SuperDropHello(id: id(n), name: name, os: .windows, visibility: vis)
}

@Suite("NB9 · the hello carries the mode")
struct NB9_HelloTests {
    @Test func everyoneIsTodaysRecord() {
        let h = hello(1)
        #expect(h.entries.map(\.key) == ["v", "id", "n", "os"])
        guard case .success(let back) = SuperDropHello.decode(txt: h.txtData()) else { Issue.record("no read"); return }
        #expect(back.visibility == .everyone && back.name == "OFFICE-PC")
    }

    @Test func trustedOnlyHasNoNameAndSaysSo() throws {
        let h = hello(1, name: "Anna's MacBook", .trustedOnly)
        #expect(h.entries.map(\.key) == ["v", "id", "os", "vis"])
        let text = String(decoding: h.txtData(), as: UTF8.self)
        #expect(!text.contains("Anna") && text.contains("vis=trusted"))
        guard case .success(let back) = SuperDropHello.decode(txt: h.txtData()) else { Issue.record("no read"); return }
        #expect(back.visibility == .trustedOnly)
        // an old reader (no knowledge of `vis`) shows the fallback name
        #expect(back.name == SuperDropName.fallback(for: id(1)))
    }

    @Test func onlyTheExactWordRestricts() {
        for (value, expected) in [("trusted", SuperDropWireVisibility.trustedOnly), ("TRUSTED", .trustedOnly), ("everyone", .everyone), ("trusted ", .everyone), ("", .everyone), ("maybe", .everyone)] {
            #expect(SuperDropWireVisibility(txt: Data(value.utf8)) == expected, "\(value)")
        }
        #expect(SuperDropWireVisibility(txt: nil) == .everyone)
    }

    @Test func nobodyAnnouncesNothing() {
        #expect(SuperDropVisibility.nobody.wire == nil)
        #expect(SuperDropVisibility.everyone.wire == .everyone)
        #expect(SuperDropVisibility.trusted.wire == .trustedOnly)
    }
}

@Suite("NB9 · what a reader draws")
struct NB9_ReaderTests {
    @Test func everyoneVisibleIsDrawnAsBefore() {
        let shown = SuperDropReader.shown(hello(1), trust: SuperDropTrustBook())
        #expect(shown?.name == "OFFICE-PC")
    }

    @Test func aStrangerWhoHidesIsNotDrawn() {
        #expect(SuperDropReader.shown(hello(1, .trustedOnly), trust: SuperDropTrustBook()) == nil)
    }

    @Test func aTrustedOneIsDrawnUnderTheStoredName() {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "Office", now: now)
        let shown = SuperDropReader.shown(SuperDropHello(id: id(1), name: SuperDropName.fallback(for: id(1)), os: .windows, visibility: .trustedOnly), trust: book)
        #expect(shown?.name == "Office")
    }

    @Test func aBlockedOneWhoHidesIsNotDrawn() {
        var book = SuperDropTrustBook()
        book.block(id(1), name: "X", now: now)
        #expect(SuperDropReader.shown(hello(1, .trustedOnly), trust: book) == nil)
    }

    @Test func aLookalikeNameDoesNotHelp() {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "Office", now: now)
        // another ID with the same name that hides is a stranger
        #expect(SuperDropReader.shown(hello(2, name: "Office", .trustedOnly), trust: book) == nil)
    }
}

@Suite("NB9 · who may ask")
struct NB9_GateTests {
    private func book() -> SuperDropTrustBook {
        var b = SuperDropTrustBook()
        b.trust(id(1), name: "Anna", now: now)
        b.block(id(3), name: "Bad", now: now)
        return b
    }

    @Test func gatePerModeAndPeer() {
        let b = book()
        for peer in [id(1), id(2), id(3)] { #expect(SuperDropVisibilityGate.allows(.everyone, peer: peer, trust: b)) }
        #expect(SuperDropVisibilityGate.allows(.trusted, peer: id(1), trust: b))
        #expect(!SuperDropVisibilityGate.allows(.trusted, peer: id(2), trust: b))
        #expect(!SuperDropVisibilityGate.allows(.trusted, peer: id(3), trust: b))
        for peer in [id(1), id(2), id(3)] { #expect(!SuperDropVisibilityGate.allows(.nobody, peer: peer, trust: b)) }
    }

    @Test func aRefusalIsTheStrangerLimitAnswerAndCountsNothing() {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SuperDropTrustStore(settings: SettingsStore(userData: root))
        store.update { $0.trust(id(1), name: "Anna", now: now) }
        let admitter = SuperDropAdmitter(store: store, mode: { .trusted })
        #expect(admitter.admit(id(1)) == .show)
        for _ in 0..<20 {
            #expect(admitter.admit(id(2)) == .limited(waitSeconds: SuperDropVisibilityGate.refusalWaitSeconds))
        }
        // nothing of it was counted: once visible again the stranger is let in
        let open = SuperDropAdmitter(store: store, mode: { .everyone })
        #expect(open.admit(id(2)) == .show)
    }

    @Test func nobodyRefusesEvenATrustedComputer() {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SuperDropTrustStore(settings: SettingsStore(userData: root))
        store.update { $0.trust(id(1), name: "Anna", now: now) }
        #expect(SuperDropAdmitter(store: store, mode: { .nobody }).admit(id(1)) == .limited(waitSeconds: SuperDropVisibilityGate.refusalWaitSeconds))
    }

    @Test func defaultModeIsEveryone() {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(SuperDropAdmitter(store: SuperDropTrustStore(settings: SettingsStore(userData: root))).admit(id(9)) == .show)
    }
}

@Suite("NB9 · accept without asking")
struct NB9_AutoAcceptTests {
    @Test func onlyATrustedComputerWithTheSwitchOn() {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "Anna", now: now)
        #expect(!SuperDropAutoAccept.applies(to: id(1), trust: book))  // off by default
        book.setAcceptWithoutAsking(id(1), true)
        #expect(SuperDropAutoAccept.applies(to: id(1), trust: book))
        #expect(!SuperDropAutoAccept.applies(to: id(2), trust: book))  // a stranger, also one with Anna's name
        book.block(id(1), name: "Anna", now: now)
        #expect(!SuperDropAutoAccept.applies(to: id(1), trust: book))
    }

    @Test func stopTrustingTurnsItOff() {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "Anna", now: now)
        book.setAcceptWithoutAsking(id(1), true)
        book.stopTrusting(id(1))
        book.trust(id(1), name: "Anna", now: now)
        #expect(!SuperDropAutoAccept.applies(to: id(1), trust: book))
    }

    @Test func aSwitchOnAnUntrustedIDChangesNothing() {
        var book = SuperDropTrustBook()
        book.setAcceptWithoutAsking(id(5), true)
        #expect(!SuperDropAutoAccept.applies(to: id(5), trust: book))
    }

    @Test func anOlderFileWithoutTheFieldReadsAsOff() throws {
        let json = #"{"trusted":[{"id":"\#(id(1).string)","name":"Anna","since":0}],"blocked":[]}"#
        let book = try JSONDecoder().decode(SuperDropTrustBook.self, from: Data(json.utf8))
        #expect(book.trustedEntry(id(1))?.acceptWithoutAsking == false)
    }

    @Test func aDamagedTrustFileMeansNoAutoAccept() throws {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SuperDropTrustStore(settings: SettingsStore(userData: root))
        store.update {
            $0.trust(id(1), name: "Anna", now: now)
            $0.setAcceptWithoutAsking(id(1), true)
        }
        #expect(SuperDropAutoAccept.applies(to: id(1), trust: store.book()))
        let file = root.appendingPathComponent("settings/\(SuperDropTrustStore.namespace).json")
        try Data("{\"trusted\": [".utf8).write(to: file)
        let helper = SuperDropTrustStore(settings: SettingsStore(userData: root), readOnly: true)
        #expect(!SuperDropAutoAccept.applies(to: id(1), trust: helper.book()))
        #expect(!SuperDropAutoAccept.applies(to: id(1), trust: store.book()))
    }

    @Test func aBlockedComputerNeverAutoAcceptsEvenWithTheSwitch() {
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "Anna", now: now)
        book.setAcceptWithoutAsking(id(1), true)
        book.block(id(1), name: "Anna", now: now)
        #expect(!SuperDropAutoAccept.applies(to: id(1), trust: book))
    }

    @Test func theSwitchSurvivesTheStore() {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SuperDropTrustStore(settings: SettingsStore(userData: root))
        store.update {
            $0.trust(id(1), name: "Anna", now: now)
            $0.setAcceptWithoutAsking(id(1), true)
        }
        let helper = SuperDropTrustStore(settings: SettingsStore(userData: root), readOnly: true)
        #expect(SuperDropAutoAccept.applies(to: id(1), trust: helper.book()))
    }
}

@Suite("NB9 · the list of networks")
struct NB9_NetworkBookTests {
    private func fp(_ n: Int) -> String { String(format: "%032x", n) }

    @Test func aNewNetworkIsNobodyAndAsks() {
        let state = SuperDropNetworkBook().state(for: fp(1))
        #expect(state == SuperDropVisibilityState(mode: .nobody, isNew: true))
    }

    @Test func aNetworkThatCannotBeToldIsNewEveryTime() {
        var book = SuperDropNetworkBook()
        book.set(.everyone, for: nil, now: now)
        #expect(book.networks.isEmpty)
        #expect(book.state(for: nil) == SuperDropVisibilityState(mode: .nobody, isNew: true))
    }

    @Test func aKnownNetworkKeepsItsChoice() {
        var book = SuperDropNetworkBook()
        book.set(.trusted, for: fp(1), now: now)
        book.set(.everyone, for: fp(2), now: now)
        #expect(book.state(for: fp(1)) == SuperDropVisibilityState(mode: .trusted, isNew: false))
        #expect(book.state(for: fp(2)) == SuperDropVisibilityState(mode: .everyone, isNew: false))
        book.set(.nobody, for: fp(1), now: now.addingTimeInterval(5))
        #expect(book.state(for: fp(1)).mode == .nobody && !book.state(for: fp(1)).isNew)
    }

    @Test func theListIsBoundedAndTheOldestGoesFirst() {
        var book = SuperDropNetworkBook()
        for i in 0..<(SuperDropNetworkBook.maxNetworks + 5) { book.set(.everyone, for: fp(i), now: now.addingTimeInterval(Double(i))) }
        #expect(book.networks.count == SuperDropNetworkBook.maxNetworks)
        #expect(book.choice(for: fp(0)) == nil && book.choice(for: fp(4)) == nil)
        #expect(book.choice(for: fp(5)) != nil && book.choice(for: fp(SuperDropNetworkBook.maxNetworks + 4)) != nil)
    }

    @Test func touchingKeepsANetworkFromBeingForgotten() {
        var book = SuperDropNetworkBook()
        book.set(.everyone, for: fp(1), now: now)
        let soon = book.touch(fp(1), now: now.addingTimeInterval(60))  // too soon: no write
        let later = book.touch(fp(1), now: now.addingTimeInterval(7200))
        let unknown = book.touch(fp(9), now: now)
        #expect(!soon && later && !unknown)
    }

    @Test func aDamagedFileOrEntryIsNeverAWiderChoice() throws {
        let json = #"{"networks":[{"fingerprint":"nothex","mode":"everyone","lastSeen":0},{"fingerprint":"\#(fp(3))","mode":"wide-open","lastSeen":0},{"fingerprint":"\#(fp(4))","mode":"trusted","lastSeen":1}]}"#
        let book = try JSONDecoder().decode(SuperDropNetworkBook.self, from: Data(json.utf8))
        #expect(book.networks.map(\.fingerprint) == [fp(4)])
        #expect(book.state(for: fp(3)).isNew)
    }

    @Test func theStoreIsReadOnlyForTheHelper() {
        let root = tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = SuperDropVisibilityStore(settings: SettingsStore(userData: root))
        app.update { $0.set(.trusted, for: String(repeating: "a", count: 32), now: now) }
        let helper = SuperDropVisibilityStore(settings: SettingsStore(userData: root), readOnly: true)
        helper.update { $0.set(.everyone, for: String(repeating: "a", count: 32), now: now) }
        #expect(helper.book().choice(for: String(repeating: "a", count: 32))?.mode == .trusted)
    }
}

@Suite("NB9 · the network fingerprint")
struct NB9_FingerprintTests {
    private let service: [String: Any] = [
        "Router": "192.168.86.1", "ARPResolvedHardwareAddress": "B0:E4:D5:20:66:D4", "ARPResolvedIPAddress": "192.168.86.1", "InterfaceName": "en0",
    ]

    @Test func fromCapturedInputs() {
        let inputs = SuperDropNetworkInputs(global: ["PrimaryInterface": "en0"], service: service)
        #expect(inputs.gatewayIPv4 == "192.168.86.1" && inputs.gatewayMAC == "b0:e4:d5:20:66:d4" && inputs.interface == "en0")
        let fingerprint = SuperDropNetworkFingerprint.make(inputs)
        #expect(fingerprint == "1d4bb876bf839e70f0ce5b599dcdaba7")
        #expect(fingerprint.map(SuperDropNetworkFingerprint.isFingerprint) == true)
    }

    @Test func theSameRouterOverAnotherInterfaceIsTheSameNetwork() {
        var other = service
        other["InterfaceName"] = "en7"
        #expect(SuperDropNetworkFingerprint.make(SuperDropNetworkInputs(global: [:], service: other)) == SuperDropNetworkFingerprint.make(SuperDropNetworkInputs(global: [:], service: service)))
    }

    @Test func anotherRouterOrAnotherAddressIsAnotherNetwork() {
        var mac = service
        mac["ARPResolvedHardwareAddress"] = "b0:e4:d5:20:66:d5"
        var ip = service
        ip["Router"] = "192.168.1.1"
        ip["ARPResolvedIPAddress"] = "192.168.1.1"
        let base = SuperDropNetworkFingerprint.make(SuperDropNetworkInputs(global: [:], service: service))
        #expect(SuperDropNetworkFingerprint.make(SuperDropNetworkInputs(global: [:], service: mac)) != base)
        #expect(SuperDropNetworkFingerprint.make(SuperDropNetworkInputs(global: [:], service: ip)) != base)
    }

    @Test func aRouterAddressAloneIsNeverEnough() {
        #expect(SuperDropNetworkFingerprint.make(SuperDropNetworkInputs(gatewayIPv4: "192.168.1.1", gatewayMAC: nil)) == nil)
        #expect(SuperDropNetworkFingerprint.make(SuperDropNetworkInputs(global: ["Router": "192.168.1.1"], service: [:])) == nil)
    }

    @Test func aHardwareAddressForAnotherAddressCountsForNothing() {
        var s = service
        s["ARPResolvedIPAddress"] = "192.168.86.77"
        #expect(SuperDropNetworkInputs(global: [:], service: s).gatewayMAC == nil)
    }

    @Test func unusableInputsGiveNoFingerprint() {
        for (ip, mac) in [("0.0.0.0", "b0:e4:d5:20:66:d4"), ("300.1.1.1", "b0:e4:d5:20:66:d4"), ("10.0.0", "b0:e4:d5:20:66:d4"), ("10.0.0.1", "00:00:00:00:00:00"), ("10.0.0.1", "ff:ff:ff:ff:ff:ff"), ("10.0.0.1", "zz:e4:d5:20:66:d4"), ("10.0.0.1", "b0:e4:d5:20:66")] {
            #expect(SuperDropNetworkFingerprint.make(SuperDropNetworkInputs(gatewayIPv4: ip, gatewayMAC: mac)) == nil, "\(ip) \(mac)")
        }
    }

    @Test func oneDigitHardwareAddressPartsArePadded() {
        let inputs = SuperDropNetworkInputs(global: [:], service: ["Router": "10.0.0.1", "ARPResolvedHardwareAddress": "6:44:97:EF:48:58"])
        #expect(inputs.gatewayMAC == "06:44:97:ef:48:58")
    }

    @Test func theE2EStandInIsStableAndDefaultsToEveryone() {
        #expect(SuperDropNetworkIdentity.testFingerprint("home") == SuperDropNetworkIdentity.testFingerprint("home"))
        #expect(SuperDropNetworkIdentity.testFingerprint("home") != SuperDropNetworkIdentity.testFingerprint("cafe"))
        #expect(SuperDropNetworkIdentity.e2eDefault.unlisted == .everyone)
        #expect(SuperDropNetworkBook().state(for: SuperDropNetworkIdentity.e2eDefault.fingerprint, unlisted: .everyone) == SuperDropVisibilityState(mode: .everyone, isNew: false))
    }
}

@Suite("NB9 · where received files go")
struct NB9_ReceiveFolderTests {
    private func downloads() -> URL {
        let d = tempFolder().appendingPathComponent("Downloads")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func noChoiceIsDownloads() {
        let d = downloads()
        defer { try? FileManager.default.removeItem(at: d.deletingLastPathComponent()) }
        let r = SuperDropReceiveFolder.resolve(SuperDropReceiveChoice(), downloads: d)
        #expect(r.folder == d && !r.isChosen && r.unusable == nil)
    }

    @Test func aWorkingFolderIsUsed() {
        let d = downloads()
        let chosen = tempFolder()
        defer { try? FileManager.default.removeItem(at: d.deletingLastPathComponent()); try? FileManager.default.removeItem(at: chosen) }
        let r = SuperDropReceiveFolder.resolve(SuperDropReceiveFolder.choice(for: chosen), downloads: d)
        #expect(r.isChosen && r.folder.path == chosen.path && r.unusable == nil)
    }

    @Test func aMissingFolderFallsBackAndSaysWhy() {
        let d = downloads()
        let chosen = tempFolder()
        let choice = SuperDropReceiveChoice(path: chosen.path)
        try? FileManager.default.removeItem(at: chosen)
        defer { try? FileManager.default.removeItem(at: d.deletingLastPathComponent()) }
        let r = SuperDropReceiveFolder.resolve(choice, downloads: d)
        #expect(r.folder == d && !r.isChosen && r.unusable?.problem == .missing)
    }

    @Test func aFileIsNotAFolder() throws {
        let d = downloads()
        let root = tempFolder()
        let file = root.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: d.deletingLastPathComponent()); try? FileManager.default.removeItem(at: root) }
        let r = SuperDropReceiveFolder.resolve(SuperDropReceiveChoice(path: file.path), downloads: d)
        #expect(r.folder == d && r.unusable?.problem == .notAFolder)
    }

    @Test func aReadOnlyFolderFallsBack() throws {
        let d = downloads()
        let root = tempFolder()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: d.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: root)
        }
        let r = SuperDropReceiveFolder.resolve(SuperDropReceiveChoice(path: root.path), downloads: d)
        #expect(r.folder == d && r.unusable?.problem == .notWritable)
    }

    @Test func aRenamedFolderIsFoundByItsBookmark() throws {
        let d = downloads()
        let root = tempFolder()
        let chosen = root.appendingPathComponent("Inbox")
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        let choice = SuperDropReceiveFolder.choice(for: chosen)
        let moved = root.appendingPathComponent("Inbox 2")
        try FileManager.default.moveItem(at: chosen, to: moved)
        defer { try? FileManager.default.removeItem(at: d.deletingLastPathComponent()); try? FileManager.default.removeItem(at: root) }
        let r = SuperDropReceiveFolder.resolve(choice, downloads: d)
        #expect(r.isChosen && r.folder.lastPathComponent == "Inbox 2")
    }

    @Test func theCardIsToldOnceAndAgainAfterItWorkedAndFailedAgain() {
        let d = downloads()
        defer { try? FileManager.default.removeItem(at: d.deletingLastPathComponent()) }
        var choice = SuperDropReceiveChoice(path: "/nonexistent/se-nb9-gone")
        let broken = SuperDropReceiveFolder.resolve(choice, downloads: d)
        #expect(SuperDropReceiveFolder.notice(for: broken, choice: choice)?.problem == .missing)
        choice = SuperDropReceiveFolder.noting(choice, resolution: broken)
        #expect(SuperDropReceiveFolder.notice(for: broken, choice: choice) == nil)  // told once
        let working = SuperDropReceiveFolder.resolve(SuperDropReceiveChoice(), downloads: d)
        choice = SuperDropReceiveFolder.noting(choice, resolution: working)
        #expect(choice.toldAbout == nil)
        choice.path = "/nonexistent/se-nb9-gone"
        #expect(SuperDropReceiveFolder.notice(for: broken, choice: choice) != nil)
    }

    @Test func theHelperReadsWhatTheAppWrote() {
        let root = tempFolder()
        let chosen = tempFolder()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: chosen) }
        let env = AppEnvironment(env: ["SE_E2E": "1", "SE_USER_DATA": root.path, "SE_HOME": root.path], realHome: root)
        SuperDropReceiveStore(settings: SettingsStore(userData: root)).save(SuperDropReceiveFolder.choice(for: chosen))
        let helper = SuperDropReceiveStore(settings: SettingsStore(userData: root), readOnly: true)
        #expect(helper.resolve(environment: env).folder.path == chosen.path)
        helper.save(SuperDropReceiveChoice())  // read only: nothing written
        #expect(helper.choice().path == chosen.path)
    }
}

@Suite("NB9 · the rule book's samples (visibility.json)")
struct NB9_SampleTests {
    private static func load() throws -> [String: Any] {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("docs/superdrop/samples/visibility.json").path) {
            let up = dir.deletingLastPathComponent()
            if up == dir { throw CocoaError(.fileNoSuchFile) }
            dir = up
        }
        let data = try Data(contentsOf: dir.appendingPathComponent("docs/superdrop/samples/visibility.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func bytes(_ hex: String) -> Data {
        var out = Data()
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            out.append(UInt8(hex[i..<j], radix: 16)!)
            i = j
        }
        return out
    }

    private static func sid(_ text: String) throws -> SuperDropID { try #require(SuperDropID.parse(text)) }

    @Test func hellos() throws {
        let doc = try Self.load()
        for item in try #require(doc["hellos"] as? [[String: Any]]) {
            let name = item["name"] as! String
            let h = item["hello"] as! [String: Any]
            guard let hex = item["txt_hex"] as? String else {
                #expect(h["vis"] as? String == "nobody", "\(name)")
                continue
            }
            let mode = h["vis"] as! String
            let os: SuperDropOS = (h["os"] as! String) == "win" ? .windows : .mac
            let hello = SuperDropHello(id: try Self.sid(h["id"] as! String), name: h["n"] as! String, os: os, model: h["md"] as? String, visibility: mode == "trusted" ? .trustedOnly : .everyone)
            #expect(hello.txtData() == Self.bytes(hex), "\(name)")
            guard case .success(let back) = SuperDropHello.decode(txt: Self.bytes(hex)) else { Issue.record("\(name): no read"); continue }
            let reads = item["reads_as"] as! [String: Any]
            #expect(back.id.string == reads["id"] as? String && back.name == reads["n"] as? String && (back.visibility == .trustedOnly) == ((reads["vis"] as? String) == "trusted"), "\(name)")
        }
    }

    @Test func decode() throws {
        for item in try #require(try Self.load()["decode"] as? [[String: Any]]) {
            guard case .success(let h) = SuperDropHello.decode(txt: Self.bytes(item["txt_hex"] as! String)) else { Issue.record("\(item["name"]!): no read"); continue }
            #expect((h.visibility == .trustedOnly) == ((item["vis"] as? String) == "trusted"), "\(item["name"]!)")
        }
    }

    @Test func readers() throws {
        for item in try #require(try Self.load()["readers"] as? [[String: Any]]) {
            var book = SuperDropTrustBook()
            for t in item["trusted"] as! [[String: Any]] { book.trust(try Self.sid(t["id"] as! String), name: t["name"] as! String, now: now) }
            for b in item["blocked"] as! [String] { book.block(try Self.sid(b), name: "x", now: now) }
            let h = item["hello"] as! [String: Any]
            let hello = SuperDropHello(id: try Self.sid(h["id"] as! String), name: (h["n"] as? String) ?? "Computer", os: .mac, visibility: (h["vis"] as! String) == "trusted" ? .trustedOnly : .everyone)
            let shown = SuperDropReader.shown(hello, trust: book)
            let expect = item["expect"] as! [String: Any]
            #expect((shown != nil) == (expect["shown"] as! Bool), "\(item["name"]!)")
            if let name = expect["name"] as? String { #expect(shown?.name == name, "\(item["name"]!)") }
        }
    }

    @Test func gateAndAutoAccept() throws {
        let doc = try Self.load()
        var book = SuperDropTrustBook()
        book.trust(id(1), name: "T", now: now)
        book.block(id(3), name: "B", now: now)
        let peers = ["trusted": id(1), "stranger": id(2), "blocked": id(3)]
        for item in try #require(doc["gate"] as? [[String: Any]]) {
            let mode = SuperDropVisibility(rawValue: item["mode"] as! String)!
            #expect(SuperDropVisibilityGate.allows(mode, peer: peers[item["peer"] as! String]!, trust: book) == (item["let_in"] as! Bool), "\(item)")
        }
        for item in try #require(doc["auto_accept"] as? [[String: Any]]) {
            var b = SuperDropTrustBook()
            if item["trusted"] as! Bool { b.trust(id(1), name: "T", now: now) }
            b.setAcceptWithoutAsking(id(1), item["switch"] as! Bool)
            if item["blocked"] as! Bool { b.block(id(1), name: "T", now: now) }
            // "proved by TLS" is the session's: without it the app has no ID to ask about
            let applies = (item["proved_by_tls"] as! Bool) && SuperDropAutoAccept.applies(to: id(1), trust: b)
            #expect(applies == (item["accept"] as! Bool), "\(item["name"]!)")
        }
    }

    @Test func fingerprints() throws {
        for item in try #require(try Self.load()["fingerprints"] as? [[String: Any]]) {
            let inputs = SuperDropNetworkInputs(gatewayIPv4: item["router"] as! String, gatewayMAC: item["router_mac"] as? String)
            #expect(SuperDropNetworkFingerprint.make(inputs) == item["fingerprint"] as? String, "\(item["name"]!)")
        }
    }

    @Test func links() throws {
        for item in try #require(try Self.load()["links"] as? [[String: Any]]) {
            let inputs = SuperDropNetworkInputs(
                gatewayIPv4: item["router"] as? String, gatewayMAC: item["router_mac"] as? String, isWired: item["wired"] as! Bool, addresses: item["addresses"] as! [String])
            let link = SuperDropNetworkFingerprint.link(inputs)
            #expect(link.fingerprint == item["fingerprint"] as? String, "\(item["name"]!)")
            #expect(link.isPending == (item["pending"] as! Bool), "\(item["name"]!)")
        }
    }

    @Test func networksAtOnce() throws {
        for item in try #require(try Self.load()["networks"] as? [[String: Any]]) {
            var book = SuperDropNetworkBook()
            var links: [SuperDropNetworkLink] = []
            for (index, n) in (item["networks"] as! [[String: Any]]).enumerated() {
                if n["pending"] as! Bool { links.append(.pending); continue }
                let key = String(format: "%032x", index + 1)
                links.append(SuperDropNetworkLink(fingerprint: key))
                if let answer = n["answer"] as? String { book.set(SuperDropVisibility(rawValue: answer)!, for: key, now: Date(timeIntervalSince1970: 1_800_000_000)) }
            }
            let state = book.state(for: links, pendingExpired: item["pending_expired"] as! Bool)
            #expect(state.mode.rawValue == item["mode"] as? String, "\(item["name"]!)")
            #expect(state.isNew == (item["asks"] as! Bool), "\(item["name"]!)")
        }
    }
}

@Suite("NB9 · several networks, cables and the wake-up")
struct NB9_NetworksAtOnceTests {
    private let wifi = SuperDropNetworkInputs(global: ["PrimaryInterface": "en0"], service: ["Router": "192.168.86.1", "ARPResolvedHardwareAddress": "B0:E4:D5:20:66:D4", "ARPResolvedIPAddress": "192.168.86.1", "InterfaceName": "en0", "Addresses": ["192.168.86.179"]], setup: ["Hardware": "AirPort"])
    // captured on a Mac with a cable straight to another Mac: only self-assigned addresses, no router
    private let cable = SuperDropNetworkInputs(global: [:], service: ["Addresses": ["169.254.46.12"], "InterfaceName": "en7"], setup: ["Hardware": "Ethernet"])
    private let wifiNoRouter = SuperDropNetworkInputs(global: [:], service: ["Addresses": ["169.254.9.9"], "InterfaceName": "en0"], setup: ["Hardware": "AirPort"])
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aCableWithNoRouterIsOneStableNetwork() {
        let a = SuperDropNetworkFingerprint.link(cable)
        var other = cable
        other.addresses = ["169.254.201.5"]  // a new self-assigned number at the next plug-in
        other.interface = "en3"
        #expect(a.fingerprint != nil && !a.isPending)
        #expect(SuperDropNetworkFingerprint.link(other) == a, "a new address or adapter is still the cable")
        #expect(a.fingerprint != SuperDropNetworkFingerprint.link(wifi).fingerprint)
        #expect(a.fingerprint.map(SuperDropNetworkFingerprint.isFingerprint) == true)
    }

    @Test func aWirelessLinkWithNoRouterCannotBeToldAndAsksEveryTime() {
        #expect(SuperDropNetworkFingerprint.link(wifiNoRouter) == .unknown)
        #expect(SuperDropNetworkFingerprint.link(SuperDropNetworkInputs()) == .unknown)
        #expect(SuperDropNetworkFingerprint.link(SuperDropNetworkInputs(isWired: true, addresses: [])) == .unknown)
    }

    @Test func aRouterWhoseAddressIsNotResolvedYetIsPendingNotNew() {
        var waking = wifi
        waking.gatewayMAC = nil
        #expect(SuperDropNetworkFingerprint.link(waking) == .pending)
        var bad = wifi
        bad.gatewayIPv4 = "300.1.1.1"
        #expect(SuperDropNetworkFingerprint.link(bad) == .unknown)
    }

    @Test func aWakeUpOrALeaseOnAKnownNetworkNeverAsksAndNeverShowsMore() {
        var book = SuperDropNetworkBook()
        let home = SuperDropNetworkFingerprint.link(wifi)
        book.set(.trusted, for: home.fingerprint, now: now)
        // the same network again: the address renewed, the interface name the same
        #expect(book.state(for: [home]) == SuperDropVisibilityState(mode: .trusted, isNew: false))
        // for a moment the router's hardware address is not there: quiet, no question, nothing announced
        let waking = book.state(for: [.pending])
        #expect(waking.isPending && !waking.isNew && waking.mode == .nobody)
        // and back: the same choice, no question
        #expect(book.state(for: [home]) == SuperDropVisibilityState(mode: .trusted, isNew: false))
    }

    @Test func aPendingReadingThatNeverResolvesAsksAfterThirtySeconds() {
        var tracker = SuperDropPendingTracker()
        tracker.note(pending: true, now: now)
        #expect(!tracker.expired(now: now.addingTimeInterval(29)))
        tracker.note(pending: true, now: now.addingTimeInterval(29))
        #expect(tracker.expired(now: now.addingTimeInterval(30)))
        let book = SuperDropNetworkBook()
        #expect(book.state(for: [.pending], pendingExpired: true) == SuperDropVisibilityState(mode: .nobody, isNew: true))
        tracker.note(pending: false, now: now.addingTimeInterval(31))
        #expect(!tracker.expired(now: now.addingTimeInterval(100)), "a reading that resolved starts the count again")
    }

    @Test func theMostRestrictiveNetworkRulesAndAnyUnansweredOneAsks() {
        var book = SuperDropNetworkBook()
        let home = SuperDropNetworkFingerprint.link(wifi)
        let wire = SuperDropNetworkFingerprint.link(cable)
        book.set(.everyone, for: home.fingerprint, now: now)
        #expect(book.state(for: [home, wire]) == SuperDropVisibilityState(mode: .nobody, isNew: true), "the cable was never answered")
        book.set(.trusted, for: wire.fingerprint, now: now)
        #expect(book.state(for: [home, wire]) == SuperDropVisibilityState(mode: .trusted, isNew: false))
        book.set(.nobody, for: home.fingerprint, now: now)
        #expect(book.state(for: [home, wire]).mode == .nobody)
        #expect(book.state(for: [home, wire]).isNew == false)
    }

    @Test func noNetworkAtAllShowsNothingAndAsksNothing() {
        #expect(SuperDropNetworkBook().state(for: []) == SuperDropVisibilityState(mode: .nobody, isNew: false))
    }

    @Test func anAnswerForANetworkThatCannotBeToldIsKeptForThisRunOnly() {
        let book = SuperDropNetworkBook()
        #expect(book.state(for: [.unknown], unknownChoice: .everyone) == SuperDropVisibilityState(mode: .everyone, isNew: false))
        #expect(book.state(for: [.unknown]) == SuperDropVisibilityState(mode: .nobody, isNew: true))
    }

    @Test func theTestStandInsNameSeveralNetworks() {
        #expect(SuperDropNetworkIdentity.testIdentity("a,b").links.count == 2)
        #expect(SuperDropNetworkIdentity.testIdentity("offline").links.isEmpty)
        #expect(SuperDropNetworkIdentity.testIdentity("pending").links == [.pending])
        #expect(SuperDropNetworkIdentity.testIdentity("none").links == [.unknown])
    }
}
