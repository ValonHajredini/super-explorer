import E2EKit
import Foundation
import Testing

/// NB7 — Super Drop: trust a computer, or block it. Real apps (each its own user data, home, name and hardware ID) find each other
/// through NB1's directory transport and talk real TLS 1.3 over loopback; the codes are the real ones both sides compute from the two
/// IDs and the two nonces (rule book §14). Nothing real is asked of macOS: notifications are the recording stand-in, the login item a
/// recording fake. The "They match" presses are real clicks on the cards and on the node; `superdrop.test.pair-match` is only used
/// where a test is about something else than the click.
///
/// Hand checks (cannot be made here): two real Macs whose people compare the code, and the real notification with the code in its body.
@Suite("NB7 · Super Drop: trust a computer, or block it", .serialized)
struct SuperDropTrustTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer

    // MARK: helpers

    static func trust(_ state: AppState) -> JSONValue { state.feature("superdrop")["trust"] }
    static func trustedIDs(_ state: AppState) -> [String] { trust(state)["trusted"].array.compactMap { $0["id"].string } }
    static func blockedIDs(_ state: AppState) -> [String] { trust(state)["blocked"].array.compactMap { $0["id"].string } }

    /// The six digits out of a line like "Code 482 913 — check that OFFICE-PC shows the same" (the names in these tests have no digits).
    static func digits(_ text: String?) -> String { String((text ?? "").filter(\.isNumber)) }

    static func smallFile(_ computer: Computer, _ name: String = "Report.pdf") throws -> String {
        try SuperDropSendTests.makeFile(in: computer.home.path("Documents"), name: name, bytes: 120_000).path
    }

    /// The node picked, then a File menu line (the node's context menu runs the same code; a SwiftUI menu cannot be opened by a test).
    static func nodeMenu(_ computer: Computer, on peerID: String, _ title: String) async throws {
        try await computer.app.click(identifier: "superdrop.peer:\(peerID)")
        let result = try await computer.app.menu(["File", title])
        #expect(result.found && result.performed, "File ▸ \(title) ran on \(computer.name)")
    }

    /// Both sides see each other and the maps are open.
    static func seeEachOther(_ a: Computer, _ b: Computer) async throws {
        let aID = try await a.id()
        let bID = try await b.id()
        try await a.app.waitUntil(timeout: 10, "\(b.name) on \(a.name)'s map and reachable") {
            $0.feature("superdrop")["peers"].array.contains { $0["id"].string == bID } && $0.feature("superdrop")["endpoints"][bID].string != nil
        }
        try await b.app.waitUntil(timeout: 10, "\(a.name) on \(b.name)'s map and reachable") {
            $0.feature("superdrop")["peers"].array.contains { $0["id"].string == aID } && $0.feature("superdrop")["endpoints"][aID].string != nil
        }
    }

    /// "Trust…" from `a` on `b` with no file: the request card on `b`, the code on both, both press, both end up trusting.
    static func trustEachOther(_ a: Computer, _ b: Computer) async throws {
        let aID = try await a.id()
        let bID = try await b.id()
        try await nodeMenu(a, on: bID, "Trust Computer with Super Drop…")
        try await Self.waitForRequest(a, b)
        _ = try await b.app.waitForElement(timeout: 10, "the request card with its code") { $0.identifier == "superdrop.pair-request.map.code" }
        _ = try await a.app.waitForElement(timeout: 10, "the code under \(b.name)") { $0.identifier == "superdrop.pair-code:\(bID)" }
        let theirs = Self.digits(try await b.app.elements().text(identifier: "superdrop.pair-request.map.code"))
        let mine = Self.digits(try await a.app.elements().text(identifier: "superdrop.pair-code:\(bID)"))
        #expect(theirs.count == 6 && theirs == mine, "both screens show the same six digits: \(theirs) / \(mine)")
        try await b.app.click(identifier: "superdrop.pair-request.map.match")
        try await a.app.click(identifier: "superdrop.pair-match:\(bID)")
        try await a.app.waitUntil(timeout: 10, "\(a.name) trusts \(b.name)") { trustedIDs($0).contains(bID) }
        try await b.app.waitUntil(timeout: 10, "\(b.name) trusts \(a.name)") { trustedIDs($0).contains(aID) }
    }

    /// The request reaches `b` as a pairing with no file (state first, so a failure says which half broke).
    static func waitForRequest(_ a: Computer, _ b: Computer) async throws {
        do {
            try await b.app.waitUntil(timeout: 10, "the request is on \(b.name)") { trust($0)["pairings"].array.contains { $0["incoming"].bool == true && $0["alone"].bool == true } }
            try await b.app.waitUntil(timeout: 10, "the code is on \(b.name)") { trust($0)["pairings"].array.contains { $0["incoming"].bool == true && $0["active"].bool == true && $0["code"].string != nil } }
            _ = try await b.app.waitForElement(timeout: 10, "the request card with its code") { $0.identifier == "superdrop.pair-request.map.code" }
        } catch {
            let theirs = try await b.app.state().feature("superdrop")
            let mine = try await a.app.state().feature("superdrop")
            Issue.record("no request on \(b.name): trust \(theirs["trust"]) / sender trust \(mine["trust"]) / tls \(theirs["tls"])")
            throw error
        }
    }

    static func nodeLabel(_ computer: Computer, _ peerID: String) async throws -> String {
        try await computer.app.elements().first { $0.identifier == "superdrop.peer:\(peerID)" }?.label ?? ""
    }

    static func shows(_ computer: Computer, _ identifier: String) async throws -> Bool {
        try await computer.app.element(identifier: identifier) != nil
    }

    static func quitAll(_ computers: [Computer]) async {
        for computer in computers { await computer.app.quit() }
    }

    // MARK: 1 · first contact: the same code on both screens, both press, the check stays

    @Test("A first file shows the same six digits on both screens; both press They match: a green check on both, kept after both relaunch; files stay a separate question")
    func firstContact() async throws {
        for appearance in [Appearance.light, .dark] {
            let suffix = appearance == .dark ? "-dark" : ""
            var net = try Net()
            defer { net.delete() }
            let (anna, office) = try await SuperDropSendTests.pair(&net, appearance: appearance)
            do {
                let annaID = try await anna.id()
                let officeID = try await office.id()
                try await SuperDropSendTests.send(from: anna, to: officeID, file: try Self.smallFile(anna))

                _ = try await office.app.waitForElement(timeout: 12, "the question card shows a code") { $0.identifier == "superdrop.question.map.code" }
                _ = try await anna.app.waitForElement(timeout: 12, "Anna is told to ask") { $0.identifier == "superdrop.pair-code:\(officeID)" }
                let els = try await office.app.elements()
                let cardLine = els.text(identifier: "superdrop.question.map.code") ?? ""
                #expect(cardLine.hasPrefix("Code ") && cardLine.contains("check that ANNA-MBP shows the same"), "the words: \(cardLine)")
                #expect(els.contains { $0.identifier == "superdrop.question.map.match" && $0.enabled }, "They match sits next to Accept / Decline")
                #expect(els.contains { $0.identifier == "superdrop.question.map.accept" } && els.contains { $0.identifier == "superdrop.question.map.decline" })
                let annaLine = try await anna.app.elements().text(identifier: "superdrop.pair-code:\(officeID)") ?? ""
                #expect(annaLine.hasPrefix("Ask them to check code "), "the sender's words: \(annaLine)")
                let theirs = Self.digits(cardLine)
                #expect(theirs.count == 6 && theirs == Self.digits(annaLine), "the same six digits on both screens: \(cardLine) / \(annaLine)")
                // nothing is trusted before both people said yes
                let w0 = try await office.app.state()
                let w1 = try await anna.app.state()
                #expect(Self.trustedIDs(w0).isEmpty && Self.trustedIDs(w1).isEmpty)
                let w2 = try await Self.nodeLabel(anna, officeID)
                #expect(!(w2).contains("trusted"))
                try await office.app.screenshot("NB7-code\(suffix)")

                // one person pressing is not enough
                try await office.app.click(identifier: "superdrop.question.map.match")
                _ = try await office.app.waitForElement(timeout: 8, "Office waits for Anna") { $0.identifier == "superdrop.question.map.waiting" }
                try await Task.sleep(for: .milliseconds(600))
                let w3 = try await office.app.state()
                #expect(Self.trustedIDs(w3).isEmpty, "a side marks the other trusted only when BOTH pressed")
                let w4 = try await anna.app.state()
                #expect(Self.trustedIDs(w4).isEmpty)
                try await anna.app.click(identifier: "superdrop.pair-match:\(officeID)")
                try await office.app.waitUntil(timeout: 10, "Office trusts Anna") { Self.trustedIDs($0) == [annaID] }
                try await anna.app.waitUntil(timeout: 10, "Anna trusts Office") { Self.trustedIDs($0) == [officeID] }
                let w5 = try await Self.nodeLabel(anna, officeID)
                #expect((w5).contains("trusted"), "the check is on the node")
                let w6 = try await office.app.element(identifier: "superdrop.question.map.trusted")
                #expect(w6 != nil, "and on the card")

                // trust does not decide the file: Office still answers it
                try await office.app.click(identifier: "superdrop.question.map.accept")
                try await anna.app.waitUntil(timeout: 20, "the file arrived") { SuperDropSendTests.outgoing($0)["state"].string == "sent" }

                if appearance == .light {
                    // forever: both apps quit and come back, the check is still there
                    await Self.quitAll([anna, office])
                    let annaAgain = try await SuperDropReceiveWhenClosedTests.relaunch(anna, net)
                    let officeAgain = try await SuperDropReceiveWhenClosedTests.relaunch(office, net)
                    do {
                        try await SuperDropMapTests.openMap(annaAgain)
                        try await SuperDropMapTests.openMap(officeAgain)
                        let w7 = try await annaAgain.state()
                        #expect(Self.trustedIDs(w7) == [officeID])
                        let w8 = try await officeAgain.state()
                        #expect(Self.trustedIDs(w8) == [annaID])
                        try await annaAgain.waitUntil(timeout: 10, "Office is back on the map") { $0.feature("superdrop")["peers"].array.contains { $0["id"].string == officeID } }
                        let label = try await annaAgain.elements().first { $0.identifier == "superdrop.peer:\(officeID)" }?.label ?? ""
                        #expect(label.contains("trusted"), "still trusted after a relaunch: \(label)")
                    } catch {
                        await annaAgain.quit()
                        await officeAgain.quit()
                        throw error
                    }
                    await annaAgain.quit()
                    await officeAgain.quit()
                } else {
                    await Self.quitAll([anna, office])
                }
            } catch {
                await Self.quitAll([anna, office])
                throw error
            }
        }
    }

    // MARK: 2 · They don't match

    @Test("One side presses They don't match: nothing is stored on either side and the people are told someone may be in between")
    func doNotMatch() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let officeID = try await office.id()
            try await SuperDropSendTests.send(from: anna, to: officeID, file: try Self.smallFile(anna))
            _ = try await office.app.waitForElement(timeout: 12, "the code") { $0.identifier == "superdrop.question.map.code" }
            _ = try await anna.app.waitForElement(timeout: 12, "Anna's code") { $0.identifier == "superdrop.pair-code:\(officeID)" }
            try await office.app.click(identifier: "superdrop.question.map.no-match")
            let words = "The codes don’t match. Someone may be between you and"
            _ = try await anna.app.waitForElement(timeout: 10, "Anna is told") { $0.identifier == "superdrop.pair-note:\(officeID)" }
            let note = try await anna.app.elements().text(identifier: "superdrop.pair-note:\(officeID)") ?? ""
            #expect(note.hasPrefix(words) && note.hasSuffix("Nothing was trusted."), "Anna reads: \(note)")
            _ = try await office.app.waitForElement(timeout: 10, "Office is told") { $0.identifier == "superdrop.question.map.pair-message" }
            let message = try await office.app.elements().text(identifier: "superdrop.question.map.pair-message") ?? ""
            #expect(message.hasPrefix(words) && message.contains("ANNA-MBP"), "Office reads: \(message)")
            let w9 = try await anna.app.state()
            let w10 = try await office.app.state()
            #expect(Self.trustedIDs(w9).isEmpty && Self.trustedIDs(w10).isEmpty, "nothing stored")
            // Anna pressing yes afterwards does nothing: the pairing is over
            let w11 = try await Self.shows(anna, "superdrop.pair-match:\(officeID)")
            #expect(!(w11))
            let w12 = try await Self.nodeLabel(anna, officeID)
            #expect(!(w12).contains("trusted"))
            try await office.app.click(identifier: "superdrop.question.map.decline")
            try await anna.app.waitUntil(timeout: 10, "declined") { SuperDropSendTests.outgoing($0)["state"].string == "declined" }
        } catch {
            await Self.quitAll([anna, office])
            throw error
        }
        await Self.quitAll([anna, office])
    }

    // MARK: 3 · Trust… with no file

    @Test("Node menu ▸ Trust… starts a pairing with no file: the other side gets a small card with the code, both match, both are trusted; Not now stores nothing")
    func trustWithoutAFile() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            let officeID = try await office.id()
            // first Not now
            try await Self.nodeMenu(anna, on: officeID, "Trust Computer with Super Drop…")
            try await Self.waitForRequest(anna, office)
            let card = try await office.app.waitForElement(timeout: 10, "the request card") { $0.identifier == "superdrop.pair-request.map.title" }
            #expect(card.text == "ANNA-MBP wants to trust this Mac", "the card's title: \(card.text)")
            let line = try await office.app.elements().text(identifier: "superdrop.pair-request.map.code") ?? ""
            #expect(line.hasPrefix("Code ") && line.contains("check that ANNA-MBP shows the same"), "the card says: \(line)")
            let w13 = try await Self.shows(office, "superdrop.question.map")
            #expect(!(w13), "no file was offered")
            try await office.app.click(identifier: "superdrop.pair-request.map.not-now")
            try await office.app.waitUntil(timeout: 8, "the card is gone") { Self.trust($0)["pairings"].array.allSatisfy { $0["active"].bool != true } }
            let w14 = try await Self.shows(office, "superdrop.pair-request.map.code")
            #expect(!(w14))
            let w15 = try await office.app.state()
            let w16 = try await anna.app.state()
            #expect(Self.trustedIDs(w15).isEmpty && Self.trustedIDs(w16).isEmpty)
            // let Anna's side finish its pairing
            try await anna.app.waitUntil(timeout: 10, "Anna's pairing is over") { Self.trust($0)["pairings"].array.allSatisfy { $0["active"].bool != true } }
            if try await Self.shows(anna, "superdrop.pair-ok:\(officeID)") { try await anna.app.click(identifier: "superdrop.pair-ok:\(officeID)") }

            // then a real one
            try await Self.trustEachOther(anna, office)
            let w17 = try await anna.app.state()
            let w18 = try await office.app.state()
            #expect(Self.trustedIDs(w17) == [officeID] && Self.trustedIDs(w18) == [annaID])
            let w19 = try await Self.nodeLabel(office, annaID)
            #expect((w19).contains("trusted"))
            // File ▸ Stop Trusting takes it away on this side only
            try await Self.nodeMenu(anna, on: officeID, "Stop Trusting Computer")
            try await anna.app.waitUntil(timeout: 5, "Anna stopped trusting") { Self.trustedIDs($0).isEmpty }
            let w20 = try await office.app.state()
            #expect(Self.trustedIDs(w20) == [annaID], "trust is local: Office keeps its own")
        } catch {
            await Self.quitAll([anna, office])
            throw error
        }
        await Self.quitAll([anna, office])
    }

    // MARK: 4 · the same name, another computer

    @Test("A computer that calls itself OFFICE-PC but is not the one that was trusted gets no check and a warning on the map and on its question card; a rename keeps the check")
    func sameNameAnotherComputer() async throws {
        for appearance in [Appearance.light, .dark] {
            let suffix = appearance == .dark ? "-dark" : ""
            var net = try Net()
            defer { net.delete() }
            let (anna, office) = try await SuperDropSendTests.pair(&net, appearance: appearance)
            var twin: Computer?
            do {
                let officeID = try await office.id()
                try await Self.trustEachOther(anna, office)

                let twinApp = try await net.launch("OFFICE-PC", appearance: appearance, env: ["SE_SUPERDROP_HARDWARE_ID": "HW-the-other-OFFICE-PC"])
                twin = twinApp
                try await twinApp.openMap()
                let twinID = try await twinApp.id()
                #expect(twinID != officeID, "another computer")
                try await Self.seeEachOther(anna, twinApp)

                // on Anna's map: the real one has the check, the twin has the warning and no check
                _ = try await anna.app.waitForElement(timeout: 8, "the twin's warning") { $0.identifier == "superdrop.lookalike:\(twinID)" }
                let els = try await anna.app.elements()
                #expect(els.text(identifier: "superdrop.lookalike:\(twinID)") == "Not the OFFICE-PC you trust")
                #expect(!els.contains { $0.identifier == "superdrop.lookalike:\(officeID)" }, "the trusted one has no warning")
                let w21 = try await Self.nodeLabel(anna, officeID)
                #expect((w21).contains("trusted"))
                let twinLabel = try await Self.nodeLabel(anna, twinID)
                #expect(!twinLabel.contains("trusted") && twinLabel.contains("Not the OFFICE-PC you trust"), "the twin's node: \(twinLabel)")
                let w22 = try await anna.app.state()
                #expect(!Self.trustedIDs(w22).contains(twinID))

                // its question card says it too
                let annaID = try await anna.id()
                try await SuperDropSendTests.send(from: twinApp, to: annaID, file: try Self.smallFile(twinApp))
                _ = try await anna.app.waitForElement(timeout: 12, "the twin's question") { $0.identifier == "superdrop.question.map.lookalike" }
                let card = try await anna.app.elements()
                #expect(card.text(identifier: "superdrop.question.map.lookalike") == "Not the OFFICE-PC you trust")
                #expect(!card.contains { $0.identifier == "superdrop.question.map.trusted" }, "no check on the card")
                #expect(card.contains { $0.identifier == "superdrop.question.map.code" }, "a stranger's question carries its code")
                try await anna.app.screenshot("NB7-trusted\(suffix)")

                // the notification says it, too (the recording stand-in)
                let delivered = try await anna.app.state().feature("superdrop")["notifications"]["delivered"].array
                let note = delivered.last { $0["category"].string == "superdrop.question" }
                #expect((note?["body"].string ?? "").contains("Not the OFFICE-PC you trust"), "the notification body: \(note?["body"].string ?? "none")")

                // block the twin: the card goes and the node is drawn blocked
                try await anna.app.click(identifier: "superdrop.question.map.block")
                try await anna.app.waitUntil(timeout: 8, "the twin is blocked") { Self.blockedIDs($0) == [twinID] }
                let w23 = try await anna.app.state()
                #expect(Self.trustedIDs(w23) == [officeID], "the real one is still trusted")

                if appearance == .light {
                    // Settings ▸ Super Drop lists both
                    try await anna.app.menu(["Super Explorer", "Settings…"])
                    try await anna.app.waitUntil("Settings is open") { $0.feature("settings")["isOpen"].bool == true }
                    let number = try #require(try await anna.app.state().feature("settings")["windowNumber"].int)
                    let settings = anna.app.overlay(number)
                    try await settings.click(label: "Super Drop")
                    _ = try await settings.waitForElement(identifier: "settings.superdrop.stop-trusting:\(officeID)", timeout: 8)
                    _ = try await settings.waitForElement(identifier: "settings.superdrop.unblock:\(twinID)", timeout: 8)
                    let list = try await settings.elements()
                    #expect(list.text(identifier: "settings.superdrop.trusted.name:\(officeID)") == "OFFICE-PC")
                    #expect((list.text(identifier: "settings.superdrop.trusted.detail:\(officeID)") ?? "").contains(String(officeID.prefix(4))), "the short ID is shown")
                    #expect(list.text(identifier: "settings.superdrop.blocked.name:\(twinID)") == "OFFICE-PC")
                    try await settings.screenshot("NB7-settings")
                    // Stop Trusting from the list
                    try await settings.click(identifier: "settings.superdrop.stop-trusting:\(officeID)")
                    try await anna.app.waitUntil(timeout: 8, "Stop Trusting did it") { Self.trustedIDs($0).isEmpty }
                    let w24 = try await anna.app.state()
                    #expect(Self.blockedIDs(w24) == [twinID])
                }
            } catch {
                await Self.quitAll([anna, office] + (twin.map { [$0] } ?? []))
                throw error
            }
            await Self.quitAll([anna, office] + (twin.map { [$0] } ?? []))
        }
    }

    // MARK: 5 · block

    @Test("Block: the next question and the next pairing request from that computer are refused at once — no card, no notification, no badge — and Unblock in Settings lets it ask again")
    func blockAndUnblock() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            let officeID = try await office.id()
            try await Self.nodeMenu(anna, on: officeID, "Block Computer with Super Drop")
            try await anna.app.waitUntil(timeout: 5, "blocked") { Self.blockedIDs($0) == [officeID] }
            _ = try await anna.app.waitForElement(timeout: 5, "the node says blocked") { $0.identifier == "superdrop.blocked:\(officeID)" }

            // a question
            try await SuperDropSendTests.send(from: office, to: annaID, file: try Self.smallFile(office))
            try await office.app.waitUntil(timeout: 12, "Office is refused") { SuperDropSendTests.outgoing($0)["state"].string == "failed" }
            let status = try await office.app.state()
            #expect((SuperDropSendTests.outgoing(status)["reason"].string ?? "").contains("is busy"), "the sender learns only what a busy computer says: \(SuperDropSendTests.outgoing(status)["reason"].string ?? "")")
            let after = try await anna.app.state()
            #expect(Self.trust(after)["blockedRefusals"].int == 1)
            #expect(after.feature("superdrop")["incoming"].array.isEmpty, "nothing was ever asked")
            #expect(after.feature("superdrop")["notifications"]["delivered"].array.isEmpty, "no notification")
            #expect((after.feature("superdrop")["notifications"]["dockBadge"].int ?? 0) == 0, "no badge")
            let w25 = try await Self.shows(anna, "superdrop.question.map")
            #expect(!(w25))
            #expect(after.feature("transfers")["questions"].array.isEmpty, "not in the popover either")

            // a pairing request with no file
            try await Self.nodeMenu(office, on: annaID, "Trust Computer with Super Drop…")
            try await anna.app.waitUntil(timeout: 12, "the request was refused") { Self.trust($0)["blockedRefusals"].int == 2 }
            let w26 = try await Self.shows(anna, "superdrop.pair-request.map.code")
            #expect(!(w26), "no card, no code")
            let pairings = Self.trust(try await anna.app.state())["pairings"].array
            #expect(pairings.isEmpty, "nothing on Anna's screen: \(pairings)")
            let w27 = try await anna.app.state()
            #expect((w27).feature("superdrop")["notifications"]["delivered"].array.isEmpty)
            // the blocked computer is still on the map, drawn as blocked
            let w28 = try await Self.shows(anna, "superdrop.peer:\(officeID)")
            #expect(w28)
            let w29 = try await Self.nodeLabel(anna, officeID)
            #expect((w29).contains("blocked"))

            // Unblock in Settings, then it can ask again
            try await anna.app.menu(["Super Explorer", "Settings…"])
            try await anna.app.waitUntil("Settings is open") { $0.feature("settings")["isOpen"].bool == true }
            let number = try #require(try await anna.app.state().feature("settings")["windowNumber"].int)
            let settings = anna.app.overlay(number)
            try await settings.click(label: "Super Drop")
            _ = try await settings.waitForElement(identifier: "settings.superdrop.unblock:\(officeID)", timeout: 8)
            try await settings.click(identifier: "settings.superdrop.unblock:\(officeID)")
            try await anna.app.waitUntil(timeout: 8, "unblocked") { Self.blockedIDs($0).isEmpty }
            try await SuperDropSendTests.send(from: office, to: annaID, file: try Self.smallFile(office, "Again.pdf"))
            try await anna.app.waitUntil(timeout: 12, "the question comes") { SuperDropSendTests.incoming($0)["state"].string == "asking" }
            let w30 = try await Self.shows(anna, "superdrop.question.map")
            #expect(w30)
            try await anna.app.click(identifier: "superdrop.question.map.decline")
        } catch {
            await Self.quitAll([anna, office])
            throw error
        }
        await Self.quitAll([anna, office])
    }

    // MARK: 6 · strangers are limited

    @Test("A stranger's 4th question in the window is refused at once with the waiting words; a trusted computer is not limited")
    func strangersAreLimited() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            for n in 1...3 {
                try await SuperDropSendTests.send(from: office, to: annaID, file: try Self.smallFile(office, "File\(n).pdf"))
                try await anna.app.waitUntil(timeout: 12, "question \(n) is asked") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" } }
                try await anna.app.click(identifier: "superdrop.question.map.decline")
                try await office.app.waitUntil(timeout: 12, "question \(n) is declined") { SuperDropSendTests.outgoing($0)["state"].string == "declined" }
            }
            // the fourth
            try await SuperDropSendTests.send(from: office, to: annaID, file: try Self.smallFile(office, "File4.pdf"))
            try await office.app.waitUntil(timeout: 12, "the 4th is refused") { SuperDropSendTests.outgoing($0)["state"].string == "failed" }
            let reason = SuperDropSendTests.outgoing(try await office.app.state())["reason"].string ?? ""
            #expect(reason.hasPrefix("ANNA-MBP isn’t taking more questions from you right now. Try again in "), "the words: \(reason)")
            #expect(reason.hasSuffix("minutes."), "the wait is in minutes: \(reason)")
            let after = try await anna.app.state()
            #expect(Self.trust(after)["limitedRefusals"].int == 1)
            #expect(!after.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" }, "no card for the 4th")
            let w31 = try await Self.shows(anna, "superdrop.question.map")
            #expect(!(w31))
            #expect(Self.trust(after)["lastLimitedWait"].int ?? 0 > 0)

        } catch {
            await Self.quitAll([anna, office])
            throw error
        }
        await Self.quitAll([anna, office])
    }

    @Test("A trusted computer is never limited: six questions in a row all reach the person")
    func trustedAreNotLimited() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let annaID = try await anna.id()
            try await Self.trustEachOther(anna, office)
            for n in 1...6 {
                try await SuperDropSendTests.send(from: office, to: annaID, file: try Self.smallFile(office, "File\(n).pdf"))
                try await anna.app.waitUntil(timeout: 12, "question \(n) is asked") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" } }
                try await anna.app.click(identifier: "superdrop.question.map.decline")
                try await office.app.waitUntil(timeout: 12, "question \(n) is declined") { SuperDropSendTests.outgoing($0)["state"].string == "declined" }
            }
            let after = try await anna.app.state()
            #expect(Self.trust(after)["limitedRefusals"].int == 0, "a trusted computer is never limited")
        } catch {
            await Self.quitAll([anna, office])
            throw error
        }
        await Self.quitAll([anna, office])
    }

    // MARK: 7 · the login helper does the same

    @Test("App closed, Receive when closed on: the helper refuses a blocked sender and limits a stranger the same way")
    func theHelperRefusesAndLimits() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        var zoe: Computer?
        do {
            let annaID = try await anna.id()
            let officeID = try await office.id()
            // Office blocks Anna while its app is open; the helper only reads the file
            try await Self.nodeMenu(office, on: annaID, "Block Computer with Super Drop")
            try await office.app.waitUntil(timeout: 5, "Anna is blocked") { Self.blockedIDs($0) == [annaID] }
            _ = try await SuperDropReceiveWhenClosedTests.switchedOnAndClosed(office)
            let h = try await SuperDropReceiveWhenClosedTests.helper(of: office, net)
            helper = h
            try await h.waitUntil(timeout: 15, "the helper announces") { $0["announcing"].bool == true }
            try await SuperDropReceiveWhenClosedTests.annaSeesOffice(anna, officeID)

            // a blocked sender: refused at once, nothing shown
            try await SuperDropSendTests.send(from: anna, to: officeID, file: try Self.smallFile(anna))
            try await anna.app.waitUntil(timeout: 12, "Anna is refused") { SuperDropSendTests.outgoing($0)["state"].string == "failed" }
            let refused = try await h.state()
            #expect(refused["blockedRefusals"].int == 1)
            #expect(refused["incoming"].array.isEmpty, "no question in the helper")
            #expect(SuperDropReceiveWhenClosedTests.delivered(refused, category: "superdrop.question").isEmpty, "no notification")
            #expect(refused["statusItem"]["badge"].int == 0)

            // a stranger: three questions, the fourth waits
            let zoeApp = try await net.launch("ZOE-PC")
            zoe = zoeApp
            try await zoeApp.openMap()
            try await SuperDropReceiveWhenClosedTests.annaSeesOffice(zoeApp, officeID)
            for n in 1...3 {
                try await SuperDropSendTests.send(from: zoeApp, to: officeID, file: try Self.smallFile(zoeApp, "Z\(n).pdf"))
                let asked = try await h.waitUntil(timeout: 15, "question \(n) reaches the helper") { $0["incoming"].array.contains { $0["state"].string == "asking" } }
                let transferID = asked["incoming"].array.first { $0["state"].string == "asking" }?["transferID"].string ?? ""
                _ = try await h.answer(transferID: transferID, "decline")
                try await zoeApp.app.waitUntil(timeout: 12, "declined \(n)") { SuperDropSendTests.outgoing($0)["state"].string == "declined" }
            }
            try await SuperDropSendTests.send(from: zoeApp, to: officeID, file: try Self.smallFile(zoeApp, "Z4.pdf"))
            try await zoeApp.app.waitUntil(timeout: 12, "the 4th is refused") { SuperDropSendTests.outgoing($0)["state"].string == "failed" }
            let reason = SuperDropSendTests.outgoing(try await zoeApp.app.state())["reason"].string ?? ""
            #expect(reason.hasPrefix("OFFICE-PC isn’t taking more questions from you right now. Try again in "), "the words: \(reason)")
            let end = try await h.state()
            #expect(end["limitedRefusals"].int == 1 && end["blockedRefusals"].int == 1)
            #expect(!end["incoming"].array.contains { $0["state"].string == "asking" })
        } catch {
            await helper?.quit()
            await Self.quitAll([anna] + (zoe.map { [$0] } ?? []))
            throw error
        }
        await helper?.quit()
        await Self.quitAll([anna] + (zoe.map { [$0] } ?? []))
    }
}
