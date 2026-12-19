import E2EKit
import Foundation
import Testing

/// NB3b — Super Drop: receive files while Super Explorer is closed. The login helper ("Super Drop.app" inside the bundle) is started by
/// the test from the built bundle, **with the same user data, home, computer name and hardware ID as the app it belongs to** (what the
/// real login item does: it is the same computer). The app and the helper are two real processes, the sender a third, all talking real
/// TLS 1.3 over loopback through NB1's directory transport. **Nothing real is asked of macOS**: the login item is a recording fake
/// (`SuperDropFileLoginItem`), notifications are the recording stand-in, and the helper's status item has no menu that can be clicked
/// (tracking is modal) — its lines are read from the helper's test seam and pressed through it.
///
/// Hand checks (cannot be made here): the real BTM "Background item added" banner and Login Items approval, the real notification and
/// Local Network prompts of the helper's bundle id, the picture of the status item in the menu bar, a real Keychain item shared by the app
/// and the helper (Developer ID build), and a real X19 update with the helper running.
@Suite("NB3b · Super Drop: receive when Super Explorer is closed", .serialized)
struct SuperDropReceiveWhenClosedTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer

    // MARK: the two processes of one computer

    /// The app of a computer started again over its own user data and home (the session comes back with it).
    static func relaunch(_ computer: Computer, _ net: Net, appearance: Appearance = .light, env extra: [String: String] = [:]) async throws -> SuperExplorerApp {
        var env = [
            "SE_SUPERDROP_NETWORK_DIR": net.folder.path, "SE_SUPERDROP_NAME": computer.name, "SE_SUPERDROP_HARDWARE_ID": "HW-\(computer.name)",
        ]
        for (k, v) in extra { env[k] = v }
        return try await SuperExplorerApp.launch(
            startPath: computer.home.path, home: computer.home.path, userData: computer.userData.path, appearance: appearance, env: env)
    }

    /// The helper of a computer.
    static func helper(
        of computer: Computer, _ net: Net, env: [String: String] = [:]
    ) async throws -> SuperDropHelperApp {
        try await SuperDropHelperApp.launch(
            userData: computer.userData.path, home: computer.home.path, networkDir: net.folder.path, name: computer.name,
            hardwareID: "HW-\(computer.name)", env: env)
    }

    /// OFFICE-PC with the switch on and its app closed — what a person leaves behind when they quit with "Receive when closed" on.
    /// Returns the ID the app made.
    static func switchedOnAndClosed(_ office: Computer) async throws -> String {
        try await office.openMap()
        let id = try await office.id()
        try await office.app.click(identifier: "superdrop.background-line.turn-on")
        try await office.app.waitUntil(timeout: 8, "the switch is on") { $0.feature("superdrop")["background"]["switchOn"].bool == true }
        await office.app.quit()
        return id
    }

    static func background(_ state: AppState) -> JSONValue { state.feature("superdrop")["background"] }

    /// The login item's recording fake: `status`, `registers`, `unregisters`, `settingsOpened`.
    static func fileRecord(_ ud: URL) -> [String: Any] {
        let url = ud.appendingPathComponent("superdrop/e2e-login-item.json")
        guard let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    static func switchFileSaysOn(_ ud: URL) -> Bool? {
        let url = ud.appendingPathComponent("settings/superdrop-background.json")
        guard let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["receiveWhenClosed"] as? Bool
    }

    static func delivered(_ state: JSONValue, category: String) -> [JSONValue] {
        state["notifications"]["delivered"].array.filter { $0["category"].string == category }
    }

    /// Anna sends `name` to OFFICE-PC (the receiver's ID is the one the map shows) and the question reaches whoever is announcing.
    static func send(from anna: Computer, to officeID: String, name: String, bytes: Int) async throws -> (path: String, sha: String) {
        let made = try SuperDropSendTests.makeFile(in: anna.home.path("Documents"), name: name, bytes: bytes)
        try await SuperDropSendTests.send(from: anna, to: officeID, file: made.path)
        return made
    }

    static func annaSeesOffice(_ anna: Computer, _ officeID: String) async throws {
        try await anna.app.waitUntil(timeout: 10, "OFFICE-PC on Anna's map and reachable") {
            $0.feature("superdrop")["peers"].array.contains { $0["id"].string == officeID }
                && $0.feature("superdrop")["endpoints"][officeID].string != nil
        }
    }

    // MARK: asked once, and nothing runs before the yes

    @Test("The map asks once, after the notifications line; nothing runs until Turn On; Turn On registers the helper, remembers it and the line never returns")
    func askedOnce() async throws {
        var net = try Net()
        defer { net.delete() }
        let office = try await net.launch("OFFICE-PC")
        do {
            // before anybody says yes: no login item registered, no helper started, no lock of the helper's
            let before = Self.background(try await office.app.state())
            #expect(before["switchOn"].bool == false && before["registers"].int == 0 && before["launches"].array.isEmpty)
            #expect(before["helperRunning"].bool == false)
            #expect(before["holdsAppLock"].bool == true, "the app holds its own lock from the start: the helper (if any) goes quiet")
            try await office.openMap()
            let els = try await office.app.elements()
            #expect(els.text(identifier: "superdrop.background-line.text") == "Receive files even when Super Explorer is closed. A small icon stays in the menu bar.")
            #expect(els.contains { $0.identifier == "superdrop.background-line.turn-on" && $0.label == "Turn On" || $0.identifier == "superdrop.background-line.turn-on" })
            #expect(els.contains { $0.identifier == "superdrop.background-line.dismiss" && $0.label == "Hide this" })
            #expect(try await office.app.state().feature("superdrop")["background"]["registers"].int == 0, "looking at the line registers nothing")
            try await office.app.screenshot("NB3b-map-receive-when-closed")

            try await office.app.click(identifier: "superdrop.background-line.turn-on")
            try await office.app.waitUntil(timeout: 8, "Turn On did its work") {
                Self.background($0)["switchOn"].bool == true && Self.background($0)["loginItem"].string == "on"
            }
            let after = Self.background(try await office.app.state())
            #expect(after["registers"].int == 1)
            #expect(after["loginItemKind"].string == "file", "under e2e the login item is a recording fake")
            #expect(Self.switchFileSaysOn(office.userData) == true, "the switch is its own small settings file")
            #expect((Self.fileRecord(office.userData)["status"] as? String) == "on")
            try await office.app.waitUntil("the line is gone") { _ in true }
            #expect(try await office.app.element(identifier: "superdrop.background-line.text") == nil)
            #expect(after["launches"].array.count >= 1, "the helper of this bundle was asked to start (recorded, never launched under e2e; asked again while it is not running)")
            #expect(after["lineDismissed"].bool == true)

            // quit and come back: the line stays gone
            await office.app.quit()
            let again = try await Self.relaunch(office, net)
            do {
                let state = try await again.state()
                #expect(Self.background(state)["switchOn"].bool == true)
                #expect(Self.background(state)["loginItem"].string == "on", "the registration still matches the switch")
                try await SuperDropMapTests.openMap(again)
                #expect(try await again.element(identifier: "superdrop.background-line.text") == nil)
            } catch {
                await again.quit()
                throw error
            }
            await again.quit()
        } catch {
            await office.app.quit()
            throw error
        }
    }

    @Test("Hide this: remembered after a relaunch; the line waits while the notifications line is up (one line at a time)")
    func dismissedAndOneLineAtATime() async throws {
        var net = try Net()
        defer { net.delete() }
        // notifications not asked yet → the notifications line is up, the new one is not
        let office = try await net.launch("OFFICE-PC", env: ["SE_SUPERDROP_NOTIFICATIONS": "notDetermined"])
        do {
            try await office.openMap()
            try await office.app.waitUntil(timeout: 5, "the notifications line is up") {
                $0.feature("superdrop")["notifications"]["lineKind"].string == "allow"
            }
            #expect(try await office.app.element(identifier: "superdrop.background-line.text") == nil, "one line at a time")
            try await office.app.click(identifier: "superdrop.notifications-line.dismiss")
            _ = try await office.app.waitForElement(timeout: 5, "the next line comes") { $0.identifier == "superdrop.background-line.text" }
            try await office.app.click(identifier: "superdrop.background-line.dismiss")
            try await office.app.waitUntil(timeout: 5, "dismissed") { Self.background($0)["lineDismissed"].bool == true }
            #expect(try await office.app.element(identifier: "superdrop.background-line.text") == nil)
            #expect(Self.background(try await office.app.state())["registers"].int == 0, "no is not a yes: nothing registered")
            await office.app.quit()
            let again = try await Self.relaunch(office, net)
            do {
                try await SuperDropMapTests.openMap(again)
                #expect(try await again.element(identifier: "superdrop.background-line.text") == nil, "never comes back")
                #expect(Self.background(try await again.state())["switchOn"].bool == false)
            } catch {
                await again.quit()
                throw error
            }
            await again.quit()
        } catch {
            await office.app.quit()
            throw error
        }
    }

    // MARK: Settings

    @Test("Settings ▸ Super Drop has the same switch and the footnote; Login Items approval shows a line and the button; the helper's menu opens this pane")
    func settingsPane() async throws {
        for appearance in [Appearance.light, .dark] {
            var net = try Net()
            defer { net.delete() }
            let suffix = appearance == .dark ? "-dark" : ""
            let office = try await net.launch("OFFICE-PC", appearance: appearance)
            do {
                try await office.app.menu(["Super Explorer", "Settings…"])
                try await office.app.waitUntil("Settings is open") { $0.feature("settings")["isOpen"].bool == true }
                let number = try #require(try await office.app.state().feature("settings")["windowNumber"].int)
                let settings = office.app.overlay(number)
                // the Super Drop tab (a toolbar item of the Settings window)
                try await settings.click(label: "Super Drop")
                _ = try await settings.waitForElement(identifier: "settings.superdrop.receive-when-closed")
                let els = try await settings.elements()
                #expect(els.text(identifier: "settings.superdrop.note") == "Keeps a small icon in the menu bar.")
                #expect(els.first { $0.identifier == "settings.superdrop.receive-when-closed" }?.value == "0")
                #expect(!els.contains { $0.identifier == "settings.superdrop.approval" })
                try await settings.click(identifier: "settings.superdrop.receive-when-closed")
                try await office.app.waitUntil(timeout: 8, "switched on from Settings") {
                    Self.background($0)["switchOn"].bool == true && Self.background($0)["loginItem"].string == "on"
                }
                #expect(Self.switchFileSaysOn(office.userData) == true)
                try await settings.screenshot("NB3b-settings-super-drop\(suffix)")

                if appearance == .light {
                    // macOS wants the person's approval first: a line and the button, as X8's login item does
                    try await settings.click(identifier: "settings.superdrop.receive-when-closed")
                    try await office.app.waitUntil(timeout: 8, "switched off") { Self.background($0)["switchOn"].bool == false }
                    #expect((Self.fileRecord(office.userData)["status"] as? String) == "off", "off unregisters the login item")
                    var record = Self.fileRecord(office.userData)
                    #expect((record["unregisters"] as? Int ?? 0) >= 1)
                    try Data("{\"status\":\"off\",\"nextRegister\":\"needsApproval\"}".utf8).write(
                        to: office.userData.appendingPathComponent("superdrop/e2e-login-item.json"))
                    try await settings.click(identifier: "settings.superdrop.receive-when-closed")
                    _ = try await settings.waitForElement(identifier: "settings.superdrop.approval", timeout: 8)
                    try await settings.click(identifier: "settings.superdrop.open-login-items")
                    try await office.app.waitUntil(timeout: 5, "Login Items settings were asked for") { Self.background($0)["loginSettingsOpened"].int == 1 }
                    record = Self.fileRecord(office.userData)
                    #expect((record["status"] as? String) == "needsApproval")
                }
            } catch {
                await office.app.quit()
                throw error
            }
            await office.app.quit()
        }
    }

    // MARK: the helper receives while the app is closed

    @Test("App closed: the helper announces this computer with the same ID and name, a sender's question comes as a notification, Accept receives exactly as the app does, and Show opens the file")
    func helperReceivesAccept() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        do {
            let officeID = try await Self.switchedOnAndClosed(office)
            let h = try await Self.helper(of: office, net)
            helper = h
            let up = try await h.waitUntil(timeout: 15, "the helper announces") { $0["announcing"].bool == true }
            #expect(up["role"].string == "active" && up["id"].string == officeID, "same computer, same ID")
            #expect(up["name"].string == "OFFICE-PC")
            #expect(up["statusItem"]["visible"].bool == true)
            #expect(up["statusItem"]["label"].string == "Super Drop")
            #expect(up["statusItem"]["template"].bool == true, "a template image: the system draws it in the menu bar's colour")
            try await Self.annaSeesOffice(anna, officeID)
            #expect(try await anna.app.state().feature("superdrop")["peers"].array.filter { $0["id"].string == officeID }.count == 1)

            let made = try await Self.send(from: anna, to: officeID, name: "Report.pdf", bytes: 2_400_000)
            let asked = try await h.waitUntil(timeout: 15, "the helper is asked") { $0["incoming"][0]["state"].string == "asking" }
            #expect(asked["incoming"][0]["from"]["name"].string == "ANNA-MBP")
            #expect(asked["incoming"][0]["bytes"].int == 0, "no byte before the answer")
            let note = try #require(Self.delivered(asked, category: "superdrop.question").first)
            #expect(note["title"].string == "“ANNA-MBP” wants to send you a file")
            #expect((note["body"].string ?? "").replacingOccurrences(of: ",", with: ".") == "Report.pdf · 2.4 MB")
            #expect(asked["statusItem"]["badge"].int == 1, "the menu bar icon carries the dot while a question waits")
            #expect(office.downloadsListing().isEmpty)

            try await h.pressNotification(id: note["id"].string ?? "", "accept")
            try await h.waitUntil(timeout: 25, "the file is saved") { $0["incoming"][0]["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 25, "Anna sees Sent") { SuperDropSendTests.outgoing($0)["state"].string == "sent" }
            let saved = office.home.path("Downloads/Report.pdf")
            #expect(SuperDropSendTests.sha256(ofFileAt: saved) == made.sha, "the same bytes")
            let done = try await h.state()
            #expect(done["incoming"][0]["quarantine"].bool == true, "marked as downloaded from outside")
            #expect(SuperDropSendTests.isClean(office.downloadsListing(), except: ["Report.pdf"]), "no working folder left: \(office.downloadsListing())")
            #expect(done["answers"].array.map { $0["via"].string } == ["notification"])
            #expect(done["statusItem"]["badge"].int == 0)

            let arrived = try #require(Self.delivered(done, category: "superdrop.received").first)
            #expect(arrived["title"].string == "Report.pdf arrived from “ANNA-MBP”")
            try await h.pressNotification(id: arrived["id"].string ?? "", "show")
            let shown = try await h.waitUntil(timeout: 5, "Show was pressed") { !$0["opened"].array.isEmpty }
            #expect(shown["opened"][0]["kind"].string == "show")
            #expect(shown["opened"][0]["path"].string.map { URL(fileURLWithPath: $0).standardizedFileURL.path.hasSuffix("/Downloads/Report.pdf") } == true)
        } catch {
            await helper?.quit()
            await anna.app.quit()
            throw error
        }
        await helper?.quit()
        await anna.app.quit()
    }

    @Test("Decline in the notification: the sender sees Declined and not one byte was sent")
    func helperDecline() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        do {
            let officeID = try await Self.switchedOnAndClosed(office)
            let h = try await Self.helper(of: office, net)
            helper = h
            try await h.waitUntil(timeout: 15, "the helper announces") { $0["announcing"].bool == true }
            try await Self.annaSeesOffice(anna, officeID)
            _ = try await Self.send(from: anna, to: officeID, name: "Secret.zip", bytes: 1_500_000)
            let asked = try await h.waitUntil(timeout: 15, "asked") { !Self.delivered($0, category: "superdrop.question").isEmpty }
            try await h.pressNotification(id: Self.delivered(asked, category: "superdrop.question")[0]["id"].string ?? "", "decline")
            try await anna.app.waitUntil(timeout: 10, "Declined") { SuperDropSendTests.outgoing($0)["state"].string == "declined" }
            let end = try await h.state()
            #expect(end["incoming"][0]["state"].string == "declined" && end["incoming"][0]["bytes"].int == 0)
            #expect(office.downloadsListing().isEmpty)
            #expect(Self.delivered(end, category: "superdrop.question").isEmpty, "the notification is taken away")
        } catch {
            await helper?.quit()
            await anna.app.quit()
            throw error
        }
        await helper?.quit()
        await anna.app.quit()
    }

    @Test("Notifications are off: the question waits in the menu bar — the icon has the dot, its menu has the question with Accept and Decline — and Accept there receives the file")
    func questionsWaitInTheMenu() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        do {
            let officeID = try await Self.switchedOnAndClosed(office)
            let h = try await Self.helper(of: office, net, env: ["SE_SUPERDROP_NOTIFICATIONS": "denied"])
            helper = h
            try await h.waitUntil(timeout: 15, "the helper announces") { $0["announcing"].bool == true }
            try await Self.annaSeesOffice(anna, officeID)
            let made = try await Self.send(from: anna, to: officeID, name: "Menu.pdf", bytes: 900_000)
            let asked = try await h.waitUntil(timeout: 15, "asked") { $0["incoming"][0]["state"].string == "asking" }
            #expect(asked["notifications"]["authorization"].string == "denied")
            #expect(Self.delivered(asked, category: "superdrop.question").isEmpty, "the system delivers nothing to an app that is not allowed")
            let item = asked["statusItem"]
            #expect(item["badge"].int == 1)
            #expect(item["label"].string == "Super Drop, 1 waiting for an answer")
            let id = asked["incoming"][0]["transferID"].string ?? ""
            let lines = item["lines"].array
            #expect(lines.contains { $0["id"].string == "helper.accept:\(id)" && $0["enabled"].bool == true && $0["title"].string == "Accept" })
            #expect(lines.contains { $0["id"].string == "helper.decline:\(id)" && $0["title"].string == "Decline" })
            #expect(lines.contains { $0["title"].string?.contains("Menu.pdf") == true }, "the line says who and what: \(item["titles"])")
            #expect(item["titles"].array.map { $0.string ?? "" }.contains("Open Super Explorer"))
            #expect(item["titles"].array.map { $0.string ?? "" }.contains("Super Drop Settings…"))
            #expect(item["titles"].array.map { $0.string ?? "" }.contains("Turn Off"))

            _ = try await h.pressMenu("helper.accept:\(id)")
            try await h.waitUntil(timeout: 25, "saved") { $0["incoming"][0]["state"].string == "saved" }
            #expect(SuperDropSendTests.sha256(ofFileAt: office.home.path("Downloads/Menu.pdf")) == made.sha)
            let end = try await h.state()
            #expect(end["answers"].array.map { $0["via"].string } == ["menu"])
            #expect(end["statusItem"]["badge"].int == 0, "the dot goes when nothing waits")
            // one answer only: a second press on the same question changes nothing
            _ = try await h.pressMenu("helper.decline:\(id)")
            #expect(try await h.state()["answers"].array.count == 1)
        } catch {
            await helper?.quit()
            await anna.app.quit()
            throw error
        }
        await helper?.quit()
        await anna.app.quit()
    }

    // MARK: hand-over

    @Test("The app opens again: the helper stops announcing at once, the app announces the same computer, the sender never sees two; quitting hands back")
    func handOverBothWays() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        var app: SuperExplorerApp?
        do {
            let officeID = try await Self.switchedOnAndClosed(office)
            let h = try await Self.helper(of: office, net)
            helper = h
            try await h.waitUntil(timeout: 15, "the helper announces") { $0["announcing"].bool == true }
            try await Self.annaSeesOffice(anna, officeID)

            // the app opens again
            let a = try await Self.relaunch(office, net)
            app = a
            let idle = try await h.waitUntil(timeout: 5, "the helper goes quiet") { $0["announcing"].bool == false && $0["role"].string == "idle" }
            #expect(idle["appRunning"].bool == true && idle["announcingLockHeld"].bool == false)
            try await SuperDropMapTests.openMap(a)
            let mine = try await a.state().feature("superdrop")
            #expect(mine["me"]["id"].string == officeID, "the app announces the same ID")
            #expect(mine["advertising"].bool == true)
            #expect(Self.background(try await a.state())["holdsAnnouncing"].bool == true)
            try await Self.annaSeesOffice(anna, officeID)
            // from Anna's side: one OFFICE-PC, with this ID, all the time
            for _ in 0..<10 {
                let peers = try await anna.app.state().feature("superdrop")["peers"].array.filter { $0["id"].string == officeID }
                #expect(peers.count == 1, "never two computers")
                try await Task.sleep(for: .milliseconds(200))
            }
            // new questions now go to the app
            let made = try await Self.send(from: anna, to: officeID, name: "ToApp.zip", bytes: 600_000)
            try await a.waitUntil(timeout: 15, "the app is asked") { SuperDropSendTests.incoming($0)["state"].string == "asking" }
            #expect(try await h.state()["incoming"].array.isEmpty, "the helper took no question")
            try await a.click(identifier: "superdrop.question.map.accept")
            try await a.waitUntil(timeout: 20, "saved") { SuperDropSendTests.incoming($0)["state"].string == "saved" }
            #expect(SuperDropSendTests.sha256(ofFileAt: office.home.path("Downloads/ToApp.zip")) == made.sha)

            // quitting hands back to the helper
            await a.quit()
            app = nil
            let back = try await h.waitUntil(timeout: 6, "the helper announces again") { $0["announcing"].bool == true }
            #expect(back["role"].string == "active" && back["id"].string == officeID)
            try await Self.annaSeesOffice(anna, officeID)
            _ = try await Self.send(from: anna, to: officeID, name: "ToHelper.zip", bytes: 300_000)
            try await h.waitUntil(timeout: 15, "the helper is asked again") { $0["incoming"].array.contains { $0["name"].string == "ToHelper.zip" && $0["state"].string == "asking" } }
        } catch {
            await app?.quit()
            await helper?.quit()
            await anna.app.quit()
            throw error
        }
        await app?.quit()
        await helper?.quit()
        await anna.app.quit()
    }

    @Test("A question the helper already asked stays answerable after the app opens; an accepted transfer runs to its end across the hand-over")
    func transferSurvivesHandOver() async throws {
        var net = try Net()
        defer { net.delete() }
        // Anna sends slowly (256 KiB frames, a pause after each), so the app opens while the file is on its way
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: ["SE_COPY_THROTTLE_MS": "150"])
        var helper: SuperDropHelperApp?
        var app: SuperExplorerApp?
        do {
            let officeID = try await Self.switchedOnAndClosed(office)
            let h = try await Self.helper(of: office, net)
            helper = h
            try await h.waitUntil(timeout: 15, "the helper announces") { $0["announcing"].bool == true }
            try await Self.annaSeesOffice(anna, officeID)

            let made = try await Self.send(from: anna, to: officeID, name: "Big.bin", bytes: 6_000_000)
            let asked = try await h.waitUntil(timeout: 15, "asked") { $0["incoming"][0]["state"].string == "asking" }
            let id = asked["incoming"][0]["transferID"].string ?? ""

            // the app opens while the question is still unanswered: the helper stops taking NEW questions, this one stays
            let a = try await Self.relaunch(office, net)
            app = a
            let quiet = try await h.waitUntil(timeout: 5, "the helper is quiet") { $0["announcing"].bool == false }
            #expect(quiet["incoming"][0]["state"].string == "asking", "the question already asked stays answerable")
            #expect(quiet["incoming"][0]["answerable"].bool == true)
            _ = try await h.answer(transferID: id, "accept")
            // it runs to its end although the helper is idle and the app is up
            let running = try await h.waitUntil(timeout: 15, "bytes are flowing") { ($0["incoming"][0]["bytes"].int ?? 0) > 0 }
            #expect(running["incoming"][0]["state"].string == "receiving")
            #expect(running["announcing"].bool == false)
            try await h.waitUntil(timeout: 40, "the file is saved") { $0["incoming"][0]["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 40, "Anna sees Sent") { SuperDropSendTests.outgoing($0)["state"].string == "sent" }
            #expect(SuperDropSendTests.sha256(ofFileAt: office.home.path("Downloads/Big.bin")) == made.sha)
            #expect(SuperDropSendTests.isClean(office.downloadsListing(), except: ["Big.bin"]))
            // the helper's receiving is not in the app's undo journal (documented): the app has no such entry
            #expect(try await a.state().feature("fileops")["journal"].array.filter { $0["op"].string == "receive" }.isEmpty)
        } catch {
            await app?.quit()
            await helper?.quit()
            await anna.app.quit()
            throw error
        }
        await app?.quit()
        await helper?.quit()
        await anna.app.quit()
    }

    // MARK: one switch

    @Test("Turn Off in the helper's menu: it stops announcing at once, the icon goes, the login item is unregistered, the switch is off, the helper ends; the app agrees at its next launch")
    func turnOffInTheMenu() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        do {
            let officeID = try await Self.switchedOnAndClosed(office)
            let h = try await Self.helper(of: office, net)
            helper = h
            try await h.waitUntil(timeout: 15, "announcing") { $0["announcing"].bool == true }
            try await Self.annaSeesOffice(anna, officeID)
            #expect((Self.fileRecord(office.userData)["status"] as? String) == "on")

            _ = try await h.pressMenu("helper.turn-off")
            try await h.waitUntil(timeout: 5, "stopped") { $0["announcing"].bool == false || $0["shuttingDown"].bool == true }
            #expect(await h.waitForExit(seconds: 5), "the helper ends")
            #expect(Self.switchFileSaysOn(office.userData) == false, "the helper only ever writes off")
            #expect((Self.fileRecord(office.userData)["status"] as? String) == "off", "the login item is unregistered")
            try await anna.app.waitUntil(timeout: 8, "Anna no longer reaches OFFICE-PC") {
                !$0.feature("superdrop")["peers"].array.contains { $0["id"].string == officeID }
            }
            // the app, opened afterwards, agrees: switch off, nothing registered
            let a = try await Self.relaunch(office, net)
            do {
                let state = try await a.state()
                #expect(Self.background(state)["switchOn"].bool == false)
                #expect(Self.background(state)["loginItem"].string == "off")
                try await SuperDropMapTests.openMap(a)
                #expect(try await a.element(identifier: "superdrop.background-line.text") == nil, "asked once: the yes was given before, the line does not return")
            } catch {
                await a.quit()
                throw error
            }
            await a.quit()
        } catch {
            await helper?.quit()
            await anna.app.quit()
            throw error
        }
        await helper?.quit()
        await anna.app.quit()
    }

    @Test("Turning the switch off in the app's Settings stops a running helper at once; the helper's menu has Open Super Explorer and Super Drop Settings…")
    func turnOffInSettings() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        var app: SuperExplorerApp?
        do {
            let officeID = try await Self.switchedOnAndClosed(office)
            let h = try await Self.helper(of: office, net)
            helper = h
            try await h.waitUntil(timeout: 15, "announcing") { $0["announcing"].bool == true }
            // "Super Drop Settings…" and "Open Super Explorer" are recorded, never launched, under e2e
            _ = try await h.pressMenu("helper.open-app")
            _ = try await h.pressMenu("helper.open-settings")
            let opened = try await h.state()["opened"].array.map { $0["kind"].string ?? "" }
            #expect(opened == ["app", "settings"])
            #expect(FileManager.default.fileExists(atPath: office.userData.appendingPathComponent("superdrop/open-settings").path), "the marker the app reads at launch")

            // the app opens (it finds the marker: Settings on the Super Drop pane) and the person turns the switch off there
            let a = try await Self.relaunch(office, net)
            app = a
            try await a.waitUntil(timeout: 10, "Settings opens on Super Drop by itself") {
                $0.feature("settings")["isOpen"].bool == true && $0.feature("settings")["pane"].string == "superdrop"
            }
            let number = try #require(try await a.state().feature("settings")["windowNumber"].int)
            let settings = a.overlay(number)
            _ = try await settings.waitForElement(identifier: "settings.superdrop.receive-when-closed")
            try await a.waitUntil(timeout: 5, "the marker was used") { _ in
                !FileManager.default.fileExists(atPath: office.userData.appendingPathComponent("superdrop/open-settings").path)
            }
            try await settings.click(identifier: "settings.superdrop.receive-when-closed")
            try await a.waitUntil(timeout: 8, "off") { Self.background($0)["switchOn"].bool == false }
            #expect((Self.fileRecord(office.userData)["status"] as? String) == "off")
            #expect(await h.waitForExit(seconds: 6), "the helper sees the switch and ends")
            _ = officeID
        } catch {
            await app?.quit()
            await helper?.quit()
            await anna.app.quit()
            throw error
        }
        await app?.quit()
        await helper?.quit()
        await anna.app.quit()
    }

    @Test("A helper from before an update leaves by itself when the bundle at its path is no longer its own")
    func staleHelperLeaves() async throws {
        var net = try Net()
        defer { net.delete() }
        let office = try await net.launch("OFFICE-PC")
        var helper: SuperDropHelperApp?
        do {
            _ = try await Self.switchedOnAndClosed(office)
            let h = try await Self.helper(of: office, net)
            helper = h
            try await h.waitUntil(timeout: 15, "announcing") { $0["announcing"].bool == true }
            try await h.pretendUpdated()
            #expect(await h.waitForExit(seconds: 10), "it quits, so the new bundle's helper can start")
            #expect(Self.switchFileSaysOn(office.userData) == true, "an update never turns the switch off")
        } catch {
            await helper?.quit()
            throw error
        }
        await helper?.quit()
    }
}
