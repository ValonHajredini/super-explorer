import Foundation
import Testing

@testable import SuperExplorerCore

private func id(_ n: UInt8) -> SuperDropID { SuperDropID(bytes: Array(repeating: n, count: 20))! }
private let now = Date(timeIntervalSince1970: 1_800_000_000)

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

@Suite("NB12 · the address a person types")
struct NB12_AddressTests {
    @Test func ipv4() {
        #expect(SuperDropTypedAddress.parse("192.168.1.23") == SuperDropTypedAddress(host: "192.168.1.23", port: 45871, kind: .ipv4))
        #expect(SuperDropTypedAddress.parse("  10.0.0.5:5000 \n") == SuperDropTypedAddress(host: "10.0.0.5", port: 5000, kind: .ipv4))
        #expect(SuperDropTypedAddress.parse("10.0.0.5:5000")?.text == "10.0.0.5:5000")
        #expect(SuperDropTypedAddress.parse("10.0.0.5:45871")?.text == "10.0.0.5")
    }

    @Test func ipv6NeedsBrackets() {
        #expect(SuperDropTypedAddress.parse("[fe80::1%en0]:7000") == SuperDropTypedAddress(host: "fe80::1%en0", port: 7000, kind: .ipv6))
        #expect(SuperDropTypedAddress.parse("[2001:db8::2]")?.port == 45871)
        #expect(SuperDropTypedAddress.parse("[2001:db8::2]")?.text == "[2001:db8::2]")
        #expect(SuperDropTypedAddress.parse("2001:db8::2") == nil)
        #expect(SuperDropTypedAddress.parse("fe80::1:5000") == nil)
        #expect(SuperDropTypedAddress.parse("[2001:db8::2") == nil)
        #expect(SuperDropTypedAddress.parse("[2001:db8::2]x") == nil)
        #expect(SuperDropTypedAddress.parse("[not-an-address]") == nil)
        #expect(SuperDropTypedAddress.parse("[fe80::1%]") == nil)
    }

    @Test func names() {
        #expect(SuperDropTypedAddress.parse("anna-mbp.local")?.kind == .name)
        #expect(SuperDropTypedAddress.parse("Office-PC")?.kind == .name)
        #expect(SuperDropTypedAddress.parse("office.example.com:6000")?.port == 6000)
        #expect(SuperDropTypedAddress.parse("-bad.local") == nil)
        #expect(SuperDropTypedAddress.parse("bad-.local") == nil)
        #expect(SuperDropTypedAddress.parse("a..b") == nil)
        #expect(SuperDropTypedAddress.parse(".local") == nil)
        #expect(SuperDropTypedAddress.parse("anna.local.") == nil)
        #expect(SuperDropTypedAddress.parse(String(repeating: "a", count: 64) + ".local") == nil)
        #expect(SuperDropTypedAddress.parse(Array(repeating: "abcdefghi", count: 26).joined(separator: ".")) == nil)
    }

    @Test func junk() {
        for text in ["", "   ", "http://192.168.1.2", "192.168.1.2/x", "me@192.168.1.2", "192.168.1.2 :80", "an na.local", "192.168.1.256", "1.2.3", "1.2.3.4.5", "host:0", "host:65536", "host:", ":80", "host:80:80", "名前.local", "host:+80", "host:8 0", "\u{0}"] {
            #expect(SuperDropTypedAddress.parse(text) == nil, "\(text)")
        }
        #expect(SuperDropTypedAddress.parse("host:65535")?.port == 65535)
        #expect(SuperDropTypedAddress.parse("host:1")?.port == 1)
    }

    @Test func theEndpointIsTheHostAndPort() {
        #expect(SuperDropTypedAddress.parse("127.0.0.1:9000")?.endpoint != nil)
        #expect(SuperDropTypedAddress.parse("127.0.0.1")?.fullText == "127.0.0.1:45871")
    }
}

@Suite("NB12 · which computers work together")
struct NB12_CompatibilityTests {
    @Test func theSampleLists() throws {
        let doc = try Sample.load("versions.json")
        for c in try #require(doc["lists"] as? [[String: Any]]) {
            let mine = (c["mine"] as! [NSNumber]).map(\.intValue)
            let verdict: SuperDropCompatibility
            if let peer = c["peer"] as? [NSNumber] {
                verdict = SuperDropCompatibility.decide(mine: mine, peer: peer.map(\.intValue))
            } else {
                verdict = SuperDropCompatibility.decide(mine: mine, newest: (c["v"] as! NSNumber).intValue, oldest: (c["vmin"] as? NSNumber)?.intValue)
            }
            check(verdict, c)
        }
        for c in try #require(doc["ranges"] as? [[String: Any]]) {
            let mine = (c["mine"] as! [NSNumber]).map(\.intValue)
            check(SuperDropCompatibility.decide(mine: mine, newest: (c["v"] as! NSNumber).intValue, oldest: (c["vmin"] as? NSNumber)?.intValue), c)
        }
    }

    private func check(_ verdict: SuperDropCompatibility, _ c: [String: Any]) {
        let want = c["expect"] as! [String: Any]
        let name = c["name"] as! String
        switch verdict {
        case .works(let version):
            #expect(want["result"] as? String == "works", "\(name)")
            #expect((want["chosen"] as? NSNumber)?.intValue == version, "\(name)")
        case .peerNeedsUpdate: #expect(want["result"] as? String == "peer_older", "\(name)")
        case .thisNeedsUpdate: #expect(want["result"] as? String == "peer_newer", "\(name)")
        }
    }

    @Test func theWordsNameWhoNeedsTheUpdate() {
        let older = SuperDropIncompatibility(verdict: .peerNeedsUpdate, appVersion: "0.9.12")
        #expect(older.subtitle == "Needs an update")
        #expect(older.reason(name: "ANNA-MBP").contains("ANNA-MBP has Super Explorer 0.9.12"))
        let newer = SuperDropIncompatibility(verdict: .thisNeedsUpdate)
        #expect(newer.subtitle == "Newer version of Super Explorer")
        #expect(newer.reason(name: "ANNA-MBP").hasPrefix("This Mac needs an update"))
        #expect(!SuperDropIncompatibility(verdict: .peerNeedsUpdate).reason(name: "X").contains("nil"))
    }
}

@Suite("NB12 · av and vmin in the record")
struct NB12_HelloVersionTests {
    @Test func theSampleRecords() throws {
        let doc = try Sample.load("txt.json")
        for c in try #require(doc["av_decode"] as? [[String: Any]]) {
            let expect = c["expect"] as! [String: Any]
            guard case .success(let hello) = SuperDropHello.decode(txt: Sample.hex(c["txt_hex"] as! String)) else { Issue.record("\(c["name"]!)"); continue }
            #expect(hello.appVersion == expect["av"] as? String, "\(c["name"]!)")
            #expect(hello.oldestVersion == (expect["vmin"] as! NSNumber).intValue, "\(c["name"]!)")
            #expect(hello.version == (expect["v"] as! NSNumber).intValue, "\(c["name"]!)")
        }
        for c in try #require(doc["av_encode"] as? [[String: Any]]) {
            let h = c["hello"] as! [String: Any]
            let hello = SuperDropHello(
                version: (h["v"] as! NSNumber).intValue, id: try #require(SuperDropID.parse(h["id"] as! String)), name: h["n"] as! String,
                os: SuperDropOS(token: h["os"] as! String), model: h["md"] as? String, visibility: (h["vis"] as? String) == "trusted" ? .trustedOnly : .everyone,
                colour: h["c"] as? String, appVersion: h["av"] as? String, oldestVersion: (h["vmin"] as? NSNumber)?.intValue ?? 1)
            #expect(hello.txtData() == Sample.hex(c["txt_hex"] as! String), "\(c["name"]!)")
        }
    }

    @Test func aTrustedOnlyComputerWritesNoAppVersion() {
        let hello = SuperDropHello(id: id(1), name: "X", os: .mac, visibility: .trustedOnly, appVersion: "1.0")
        #expect(!hello.entries.contains { $0.key == "av" })
    }

    @Test func theLineHelloCarriesThem() throws {
        let json = Data(#"{"t":"hello","v":[1,2],"name":"Anna","os":"mac","av":"0.9.19","vmin":2}"#.utf8)
        #expect(SuperDropMessages.helloAppVersion(json) == "0.9.19")
        #expect(SuperDropMessages.helloOldest(json, newest: 2) == 2)
        #expect(SuperDropMessages.helloOldest(json, newest: 1) == 1)
        let bad = Data(#"{"t":"hello","v":[1],"name":"Anna","os":"mac","av":"v1.2","vmin":"x"}"#.utf8)
        #expect(SuperDropMessages.helloAppVersion(bad) == nil)
        #expect(SuperDropMessages.helloOldest(bad, newest: 1) == 1)
        #expect(SuperDropMessages.errorWait(SuperDropMessages.encodeBusy(wait: 42)) == 42)
        #expect(SuperDropMessages.errorWait(SuperDropMessages.encodeBusy(wait: nil)) == nil)
    }
}

@Suite("NB12 · the typed computers")
struct NB12_TypedStoreTests {
    private func entry(_ n: UInt8, address: String = "10.0.0.\(1)", seen: TimeInterval = 0) -> SuperDropTypedEntry {
        SuperDropTypedEntry(id: id(n), name: "PC \(n)", os: "win", address: address, lastSeen: Date(timeIntervalSince1970: seen))
    }

    @Test func remembersAndUpdates() {
        var book = SuperDropTypedBook()
        book.remember(entry(1, seen: 100))
        book.remember(entry(1, address: "10.0.0.9", seen: 50))
        #expect(book.entries.count == 1)
        #expect(book.entry(id(1))?.address == "10.0.0.9")
        #expect(book.entry(id(1))?.lastSeen == Date(timeIntervalSince1970: 100))
        book.noteSeen(id(1), at: Date(timeIntervalSince1970: 200))
        #expect(book.entry(id(1))?.lastSeen == Date(timeIntervalSince1970: 200))
        book.forget(id(1))
        #expect(book.entries.isEmpty)
    }

    @Test func atMostThirtyTwoTheOneHeardFromLongestAgoGoesFirst() {
        var book = SuperDropTypedBook()
        for n in 0..<40 { book.remember(entry(UInt8(n + 1), seen: Double(n))) }
        #expect(book.entries.count == 32)
        #expect(book.entry(id(1)) == nil)
        #expect(book.entry(id(8)) == nil)
        #expect(book.entry(id(9)) != nil)
        #expect(book.entry(id(40)) != nil)
    }

    @Test func aDamagedFileIsEmptyAndADamagedEntryIsDropped() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb12-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("settings"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings/\(SuperDropTypedStore.namespace).json")
        try Data("not json at all".utf8).write(to: file)
        #expect(SuperDropTypedStore(settings: SettingsStore(userData: root)).book().entries.isEmpty)

        let good = id(2).string
        let json = """
        {"entries":[{"id":"nope","address":"1.2.3.4"},{"id":"\(good)","name":"Good","os":"mac","address":"10.0.0.2","lastSeen":1e999},{"id":"\(id(3).string)","address":"not an address"},{"id":"\(good)","address":"10.0.0.7"}]}
        """
        try Data(json.utf8).write(to: file)
        let book = SuperDropTypedStore(settings: SettingsStore(userData: root)).book()
        #expect(book.entries.count == 1)
        #expect(book.entries.first?.id == id(2))
        #expect(book.entries.first?.lastSeen.timeIntervalSince1970.isFinite == true)
    }

    @Test func theStoreWritesAndReads() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb12-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SuperDropTypedStore(settings: SettingsStore(userData: root))
        store.update { $0.remember(entry(5, address: "[fe80::1%en0]:7000", seen: 10)) }
        let again = SuperDropTypedStore(settings: SettingsStore(userData: root)).book()
        #expect(again.entry(id(5))?.address == "[fe80::1%en0]:7000")
    }
}

@Suite("NB12 · the checklist")
struct NB12_DiagnosisTests {
    private func checks(_ f: SuperDropDiagnosisFacts) -> [SuperDropCheck] { SuperDropDiagnosis.checks(for: f) }

    @Test func theOrderIsFixed() {
        #expect(checks(SuperDropDiagnosisFacts()).map(\.id) == SuperDropCheckID.allCases)
        #expect(SuperDropCheckID.allCases == [.running, .localNetwork, .firewall, .network, .vpn, .visibility, .found, .versions])
    }

    @Test func everyCheckHasItsVerdictAndAtMostOneFix() {
        var f = SuperDropDiagnosisFacts(computersOnMap: 1, sawComputer: true)
        #expect(checks(f).allSatisfy { $0.status == .ok && $0.fix == nil })

        f = SuperDropDiagnosisFacts(running: .no, notRunningReason: "Nothing is listening.")
        #expect(checks(f)[0].status == .problem && checks(f)[0].details == ["Nothing is listening."] && checks(f)[0].fix == nil)

        f = SuperDropDiagnosisFacts(localNetworkAllowed: .no)
        #expect(checks(f)[1].status == .problem && checks(f)[1].fix == .openPrivacySettings)
        #expect(checks(f)[1].sentence == "macOS doesn’t allow Super Explorer to find computers on your network.")
        f = SuperDropDiagnosisFacts(localNetworkAllowed: .unknown)
        #expect(checks(f)[1].status == .unknown && checks(f)[1].sentence == "Can’t tell whether this Mac may use your local network.")

        f = SuperDropDiagnosisFacts(firewallBlocks: .yes)
        #expect(checks(f)[2].status == .problem && checks(f)[2].fix == .openFirewallSettings)
        f = SuperDropDiagnosisFacts(firewallBlocks: .unknown)
        #expect(checks(f)[2].status == .unknown && checks(f)[2].sentence == "Can’t tell what the firewall does.")

        f = SuperDropDiagnosisFacts(onNetwork: .no)
        #expect(checks(f)[3].status == .problem && checks(f)[3].fix == nil)
        f = SuperDropDiagnosisFacts(onNetwork: .unknown)
        #expect(checks(f)[3].status == .unknown)

        f = SuperDropDiagnosisFacts(vpnOn: .yes)
        #expect(checks(f)[4].status == .problem && checks(f)[4].fix == nil)
        f = SuperDropDiagnosisFacts(vpnOn: .unknown)
        #expect(checks(f)[4].status == .unknown && checks(f)[4].sentence == "Can’t tell whether a VPN is on.")

        for mode in [SuperDropVisibility.nobody, .trusted] {
            f = SuperDropDiagnosisFacts(visibility: mode)
            #expect(checks(f)[5].status == .problem && checks(f)[5].fix == .changeVisibility)
        }
        #expect(checks(SuperDropDiagnosisFacts(visibility: .nobody))[5].sentence == "This Mac is hidden on this network.")
        #expect(checks(SuperDropDiagnosisFacts(visibility: .trusted))[5].sentence == "This Mac only shows itself to computers you trust on this network.")
    }

    @Test func checkSevenWaitsForTheChecksItDependsOnAndNamesThem() {
        // §19.1.1: the service, the system's leave and a network are what looking needs; each is named in the sentence
        let dependent: [(SuperDropDiagnosisFacts, String)] = [
            (SuperDropDiagnosisFacts(running: .no), "Super Drop is running"),
            (SuperDropDiagnosisFacts(localNetworkAllowed: .no), "Local Network access"),
            (SuperDropDiagnosisFacts(onNetwork: .no), "A network"),
        ]
        for (f, name) in dependent {
            var f = f
            f.secondsLooking = 60
            let found = checks(f)[6]
            #expect(found.status == .unknown && found.sentence == "Computers on this network: not checked yet. Fix “\(name)” first." && found.fix == nil, "\(found.sentence)")
        }
        // the firewall, a VPN and who can see this Mac are independent facts: each is judged on its own and none holds the look back (they may be why nothing is found)
        for f in [SuperDropDiagnosisFacts(firewallBlocks: .yes), SuperDropDiagnosisFacts(vpnOn: .yes), SuperDropDiagnosisFacts(visibility: .nobody)] {
            var f = f
            f.secondsLooking = 60
            let found = checks(f)[6]
            #expect(found.status == .problem, "\(found.sentence)")
        }
        // "can't tell" is not a problem: check 7 still runs
        var f = SuperDropDiagnosisFacts(firewallBlocks: .unknown, vpnOn: .unknown)
        f.secondsLooking = 60
        #expect(checks(f)[6].status == .problem)
    }

    @Test func checkSevenLooksFor15SecondsThenBlamesTheNetwork() {
        var f = SuperDropDiagnosisFacts(secondsLooking: 3)
        #expect(checks(f)[6].status == .unknown && checks(f)[6].sentence == "Still looking for other computers…")
        f.secondsLooking = 14.9
        #expect(checks(f)[6].status == .unknown)
        f.secondsLooking = 15
        let c = checks(f)[6]
        #expect(c.status == .problem && c.fix == .connectByAddress)
        #expect(c.sentence.hasPrefix("No other computer has answered on this network."))
        #expect(c.sentence.contains("connect by address"))
        f.sawComputer = true
        #expect(checks(f)[6].status == .ok && checks(f)[6].sentence == "Another computer has been found on this network.")
    }

    @Test func aComputerOnTheMapThatNothingConnectsToIsTheSameProblem() {
        var f = SuperDropDiagnosisFacts(computersOnMap: 1, sawComputer: true, secondsLooking: 2, unreachable: ["OFFICE-PC"])
        var c = checks(f)[6]
        #expect(c.status == .problem && c.fix == .connectByAddress && c.sentence.hasPrefix("“OFFICE-PC” is on the map, but this Mac can’t connect to it."))
        f = SuperDropDiagnosisFacts(computersOnMap: 2, sawComputer: true, unreachable: ["A", "B"])
        c = checks(f)[6]
        #expect(c.status == .problem && c.sentence.hasPrefix("2 computers are on the map, but this Mac can’t connect to them."))
        // one of two works: fine
        f = SuperDropDiagnosisFacts(computersOnMap: 2, sawComputer: true, unreachable: ["A"])
        #expect(checks(f)[6].status == .ok)
    }

    @Test func versionsListEveryComputerAndOfferTheUpdateOnlyWhenThisMacIsBehind() {
        let older = SuperDropIncompatibleComputer(name: "OFFICE-PC", incompatibility: SuperDropIncompatibility(verdict: .peerNeedsUpdate, appVersion: "0.9.1"))
        var f = SuperDropDiagnosisFacts(incompatible: [older])
        var c = checks(f)[7]
        #expect(c.status == .problem && c.fix == nil && c.sentence.contains("OFFICE-PC has Super Explorer 0.9.1"))
        let newer = SuperDropIncompatibleComputer(name: "ANNA", incompatibility: SuperDropIncompatibility(verdict: .thisNeedsUpdate))
        f = SuperDropDiagnosisFacts(incompatible: [older, newer])
        c = checks(f)[7]
        #expect(c.fix == .checkForUpdates && c.details.count == 1)
        #expect(checks(SuperDropDiagnosisFacts())[7].sentence == "Every computer found works with this one.")
    }

    @Test func theFirstProblemIsTheOneToShow() {
        let f = SuperDropDiagnosisFacts(localNetworkAllowed: .no, vpnOn: .yes)
        #expect(SuperDropDiagnosis.firstProblem(checks(f))?.id == .localNetwork)
        #expect(SuperDropDiagnosis.firstProblem(checks(SuperDropDiagnosisFacts(sawComputer: true))) == nil)
    }
}

@Suite("NB12 · a typed address is turned away at the hello")
struct NB12_PeekTests {
    @Test func peekNeverCounts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb12-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SuperDropTrustStore(settings: SettingsStore(userData: root))
        let admitter = SuperDropAdmitter(store: store, limits: SuperDropStrangerLimits(perComputer: 1), clock: { now })
        for _ in 0..<5 { #expect(admitter.peek(id(7)) == .show) }
        #expect(admitter.admit(id(7)) == .show)
        // the stranger limit is the questions' business, not the line's
        #expect(admitter.peek(id(7)) == .show)
        #expect(admitter.admit(id(7)) != .show)
    }

    @Test func nobodyHidesFromEveryoneButTheTrustedAndBlockedIsRefused() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb12-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SuperDropTrustStore(settings: SettingsStore(userData: root))
        let admitter = SuperDropAdmitter(store: store, clock: { now }, mode: { .nobody })
        if case .limited = admitter.peek(id(1)) {} else { Issue.record("a stranger must be refused in Nobody") }
        let blocking = SuperDropAdmitter(store: store, clock: { now })
        store.update { $0.block(id(2), name: "X", now: now) }
        #expect(blocking.peek(id(2)) == .blocked)
        #expect(blocking.peek(id(3)) == .show)
    }
}

@Suite("NB12 · what the Mac's tools say")
struct NB12_SystemFactsTests {
    typealias F = SuperDropSystemFacts

    @Test func firewallReads() {
        #expect(F.firewallIsOn(globalState: "Firewall is enabled. (State = 1)") == true)
        #expect(F.firewallIsOn(globalState: "Firewall is disabled. (State = 0)") == false)
        #expect(F.firewallIsOn(globalState: "garbage") == nil)
        #expect(F.blocksAll("Firewall has block all state set to enabled.") == true)
        #expect(F.blocksAll("Firewall has block all state set to disabled.") == false)
        #expect(F.appIsBlocked("Incoming connection to /Applications/X.app/Contents/MacOS/X is blocked.") == true)
        #expect(F.appIsBlocked("Incoming connection to /A is permitted.") == false)
    }

    @Test func firewallVerdict() {
        let on = "Firewall is enabled. (State = 1)"
        let off = "Firewall is disabled. (State = 0)"
        let allOff = "Firewall has block all state set to disabled."
        let allOn = "Firewall has block all state set to enabled."
        let ok = "Incoming connection to /A is permitted."
        let blocked = "Incoming connection to /A is blocked."
        #expect(F.firewallBlocks(globalState: off, blockAll: nil, appBlocked: nil) == .no)
        #expect(F.firewallBlocks(globalState: on, blockAll: allOff, appBlocked: ok) == .no)
        #expect(F.firewallBlocks(globalState: on, blockAll: allOn, appBlocked: ok) == .yes)
        #expect(F.firewallBlocks(globalState: on, blockAll: allOff, appBlocked: blocked) == .yes)
        #expect(F.firewallBlocks(globalState: on, blockAll: allOff, appBlocked: nil) == .unknown)
        #expect(F.firewallBlocks(globalState: nil, blockAll: allOn, appBlocked: blocked) == .unknown)
    }

    @Test func vpnFromRoutes() {
        let plain = "default            192.168.1.1        UGScg                 en0\ndefault            fe80::%utun0       UGcIg               utun0\n"
        #expect(F.vpnTakesTraffic(routes: plain) == .no)
        let vpn = "default            10.8.0.1           UGScg               utun7\ndefault            192.168.1.1        UGScIg                en0\n"
        #expect(F.vpnTakesTraffic(routes: vpn) == .yes)
        #expect(F.vpnTakesTraffic(routes: "Routing tables\n") == .unknown)
        #expect(F.vpnConnected(ncList: "* (Connected)      ABC VPN \"Work\" [VPN:com.x]"))
        #expect(!F.vpnConnected(ncList: "Available network connection services in the current set (*=enabled):\n"))
    }
}

@Suite("NB12 · review: retries, wrong computers, addresses, wording")
struct NB12_ReviewTests {
    private static let home = String(repeating: "ab", count: 16)
    private static let office = String(repeating: "cd", count: 16)
    private func entry(_ n: UInt8, networks: [String]) -> SuperDropTypedEntry {
        SuperDropTypedEntry(id: id(n), name: "PC", os: "win", address: "10.0.0.5", lastSeen: now, networks: networks)
    }

    @Test func aRetryObeysWhatThisMacShowsOnThisNetwork() {
        let e = entry(1, networks: [Self.home])
        // everyone here, on the network the computer answered on
        #expect(SuperDropTypedRetry.mayRetry(entry: e, mode: .everyone, entryIsTrusted: false, currentNetworks: [Self.home]))
        // Nobody here: never
        #expect(!SuperDropTypedRetry.mayRetry(entry: e, mode: .nobody, entryIsTrusted: true, currentNetworks: [Self.home]))
        // only trusted: only a trusted computer
        #expect(!SuperDropTypedRetry.mayRetry(entry: e, mode: .trusted, entryIsTrusted: false, currentNetworks: [Self.home]))
        #expect(SuperDropTypedRetry.mayRetry(entry: e, mode: .trusted, entryIsTrusted: true, currentNetworks: [Self.home]))
        // another network (a café): never, whatever the mode
        for mode in SuperDropVisibility.allCases {
            #expect(!SuperDropTypedRetry.mayRetry(entry: e, mode: mode, entryIsTrusted: true, currentNetworks: [Self.office]))
        }
        // a network that cannot be told, or none yet: nothing
        #expect(!SuperDropTypedRetry.mayRetry(entry: e, mode: .everyone, entryIsTrusted: true, currentNetworks: []))
        // an entry from before the network was remembered is never retried by itself
        #expect(!SuperDropTypedRetry.mayRetry(entry: entry(2, networks: []), mode: .everyone, entryIsTrusted: true, currentNetworks: [Self.home]))
        // two links: either one will do
        #expect(SuperDropTypedRetry.mayRetry(entry: e, mode: .everyone, entryIsTrusted: false, currentNetworks: [Self.office, Self.home]))
    }

    @Test func theNetworksOfAnEntrySurviveTheFileAndAnOldFileHasNone() throws {
        var book = SuperDropTypedBook()
        book.remember(entry(1, networks: [Self.home, Self.home, "junk", Self.office]))
        let decoded = try JSONDecoder().decode(SuperDropTypedBook.self, from: JSONEncoder().encode(book))
        #expect(decoded.entries.first?.networks == [Self.home, Self.office], "no repeats, nothing this version does not make")
        let old = Data(#"{"entries":[{"id":"\#(id(3).string)","name":"PC","os":"win","address":"10.0.0.5","lastSeen":1}]}"#.utf8)
        let older = try JSONDecoder().decode(SuperDropTypedBook.self, from: old)
        #expect(older.entries.count == 1 && older.entries[0].networks.isEmpty)
        let many = entry(4, networks: (0..<20).map { String(format: "%032x", $0) })
        #expect(many.networks.count == 8)
    }

    @Test func aCertificateOfAnotherComputerIsItsOwnResult() {
        #expect(SuperDropConnectSession.classify("", refusal: "wrong computer \(id(9).string)") == .wrongComputer)
        #expect(SuperDropConnectSession.classify("", refusal: "wrong protocol") == .notSuperDrop)
        #expect(SuperDropConnectSession.classify("", refusal: "no usable key") == .tlsFailed)
    }

    @Test func theAddressLineNeverShowsALoopbackOrALinkLocalOrATunnel() {
        let all: [(name: String, address: String)] = [
            ("lo0", "127.0.0.1"), ("en1", "169.254.7.7"), ("utun3", "100.64.0.2"), ("bridge0", "192.168.2.1"), ("en0", "192.168.1.23"), ("en5", "10.0.0.4"),
            ("en0", "192.168.1.23"), ("en7", "127.0.0.2"), ("en8", "0.0.0.0"), ("en9", "224.0.0.1"), ("en2", "not-an-address"),
        ]
        #expect(SuperDropLocalAddresses.choose(from: all) == ["192.168.1.23", "10.0.0.4"])
        #expect(SuperDropLocalAddresses.choose(from: [("lo0", "127.0.0.1")]).isEmpty)
        #expect(SuperDropLocalAddresses.text(addresses: [], port: 45871) == nil)
        #expect(SuperDropLocalAddresses.text(addresses: ["192.168.1.23"], port: 45871) == "192.168.1.23")
        #expect(SuperDropLocalAddresses.text(addresses: ["192.168.1.23", "10.0.0.4"], port: 50210) == "192.168.1.23:50210, 10.0.0.4:50210")
    }

    @Test func theUpdateIsOnlyOfferedToTheComputerThatIsBehind() {
        let other = SuperDropIncompatibility(verdict: .peerNeedsUpdate, appVersion: "0.9.0")
        let mine = SuperDropIncompatibility(verdict: .thisNeedsUpdate, appVersion: nil)
        #expect(!other.thisNeedsUpdate && mine.thisNeedsUpdate)
        #expect(other.reason(name: "OFFICE-PC") == "OFFICE-PC has Super Explorer 0.9.0, which can’t work with this one. It needs an update.")
        #expect(mine.reason(name: "ANNA-MBP") == "This Mac needs an update to work with ANNA-MBP.")
        // the checklist's button follows the same side
        let facts = SuperDropDiagnosisFacts(incompatible: [SuperDropIncompatibleComputer(name: "OFFICE-PC", incompatibility: other)])
        #expect(SuperDropDiagnosis.checks(for: facts)[7].fix == nil)
        let behind = SuperDropDiagnosisFacts(incompatible: [SuperDropIncompatibleComputer(name: "ANNA-MBP", incompatibility: mine)])
        #expect(SuperDropDiagnosis.checks(for: behind)[7].fix == .checkForUpdates)
    }
}
