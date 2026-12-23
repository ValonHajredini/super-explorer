import E2EKit
import Foundation
import Testing

/// NB3 — Super Drop: a question on the other computer finds the person where they are: a system notification with Accept and Decline,
/// answered without the app coming forward, with no window open too. **The real Notification Center is never used** (an e2e app has a stand-in that
/// records what it was told, `features.superdrop.notifications`); the answers are delivered through the very entry the real delegate calls.
/// What the real banner looks like cannot be pictured from inside the app: these tests read the words, the actions and the absence of a
/// picture from what was recorded, and the real banner is a hand check.
@Suite("NB3 · Super Drop: answer from a notification", .serialized)
struct SuperDropNotificationsTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer

    static func notes(_ state: AppState) -> JSONValue { state.feature("superdrop")["notifications"] }
    static func delivered(_ state: AppState, category: String = "superdrop.question") -> [JSONValue] {
        notes(state)["delivered"].array.filter { $0["category"].string == category }
    }
    static func incoming(_ state: AppState) -> JSONValue { SuperDropSendTests.incoming(state) }
    static func answers(_ state: AppState) -> [JSONValue] { notes(state)["answers"].array }

    static func send(_ net: inout Net, name: String = "Report.pdf", bytes: Int = 2_400_000, b: [String: String] = [:], a: [String: String] = [:])
        async throws -> (anna: Computer, office: Computer, file: (path: String, sha: String), officeID: String, annaID: String)
    {
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: a, b: b)
        let made = try SuperDropSendTests.makeFile(in: anna.home.path("Documents"), name: name, bytes: bytes)
        let officeID = try await office.id()
        let annaID = try await anna.id()
        try await SuperDropSendTests.send(from: anna, to: officeID, file: made.path)
        return (anna, office, made, officeID, annaID)
    }

    static func quit(_ computers: Computer...) async {
        for computer in computers { await computer.app.quit() }
    }

    // MARK: the notification and its answers

    @Test("A question in the background: a notification with the sender and the file, Accept and Decline, no picture; Accept in it receives the file as the card does")
    func acceptInTheNotification() async throws {
        var net = try Net()
        defer { net.delete() }
        let s = try await Self.send(&net)
        do {
            try await s.office.app.waitUntil(timeout: 10, "OFFICE-PC is asked") { Self.incoming($0)["state"].string == "asking" }
            let asked = try await Self.incoming(s.office.app.state())
            try await s.office.app.waitUntil(timeout: 5, "the notification is delivered") { !Self.delivered($0).isEmpty }
            let state = try await s.office.app.state()
            let note = try #require(Self.delivered(state).first)
            #expect(Self.delivered(state).count == 1)
            #expect(note["id"].string == asked["transferID"].string, "the notification's id is the transfer's")
            #expect(note["title"].string == "“ANNA-MBP” wants to send you a file")
            // NB7: a first contact also carries the code to compare, on a line of its own under the file
            let bodyLines = (note["body"].string ?? "").replacingOccurrences(of: ",", with: ".").split(separator: "\n").map(String.init)
            #expect(bodyLines.first == "Report.pdf · 2.4 MB")
            #expect(bodyLines.dropFirst().allSatisfy { $0.hasPrefix("Code ") }, "only the code may follow: \(bodyLines)")
            #expect(note["thread"].string == s.annaID, "the notifications of one sender stack")
            #expect(note["actions"].array.map { $0["id"].string } == ["accept", "decline"])
            #expect(note["actions"].array.map { $0["title"].string } == ["Accept", "Decline"])
            #expect(note["attachments"].int == 0 && note["hasImage"].bool == false, "no picture, no preview: the sender is not trusted yet")
            #expect(note["sound"].bool == true)
            #expect(Self.notes(state)["badge"].string == "1", "the Dock icon says one question waits")
            #expect(Self.notes(state)["dockBadge"].string == "1")
            #expect(s.office.downloadsListing().isEmpty, "nothing is received before the answer")

            // Accept in the notification
            _ = try await s.office.app.command("superdrop.test.notification.accept")
            try await s.office.app.waitUntil(timeout: 20, "the file is saved") { Self.incoming($0)["state"].string == "saved" }
            try await s.anna.app.waitUntil(timeout: 20, "Anna sees Sent") { SuperDropSendTests.outgoing($0)["state"].string == "sent" }
            let saved = s.office.home.path("Downloads/Report.pdf")
            #expect(SuperDropSendTests.sha256(ofFileAt: saved) == s.file.sha, "the same bytes")
            let final = try await Self.incoming(s.office.app.state())
            #expect(final["quarantine"].bool == true, "marked as downloaded from outside")
            #expect(SuperDropSendTests.isClean(s.office.downloadsListing(), except: ["Report.pdf"]))
            let end = try await s.office.app.state()
            #expect(end.feature("fileops")["journal"].array.contains { $0["op"].string == "receive" }, "journaled, so ⌘Z works")
            #expect(Self.delivered(end).isEmpty, "the notification is gone")
            #expect(Self.notes(end)["removed"].array.contains { $0.string == asked["transferID"].string })
            #expect(Self.notes(end)["badge"].string == "", "no open question: no badge")
            #expect(end.feature("transfers")["questions"].array.isEmpty, "the card is gone")
            #expect(Self.answers(end).count == 1 && Self.answers(end)[0]["via"].string == "notification" && Self.answers(end)[0]["outcome"].string == "accept")
            #expect(Self.delivered(end, category: "superdrop.received").isEmpty, "the app was in front with a window: nobody needs a second notification")
            let els = try await s.office.app.elements()
            #expect(!els.contains { $0.identifier == "superdrop.question.map.accept" }, "no card on the map any more")
            _ = try await s.office.app.command("edit.undo")
            try await s.office.app.waitUntil(timeout: 8, "⌘Z takes it out of Downloads") { _ in !FileManager.default.fileExists(atPath: saved) }
        } catch {
            await Self.quit(s.anna, s.office)
            throw error
        }
        await Self.quit(s.anna, s.office)
    }

    @Test("Decline in the notification: the sender sees Declined and not one byte was sent")
    func declineInTheNotification() async throws {
        var net = try Net()
        defer { net.delete() }
        let s = try await Self.send(&net, name: "Secret.zip", bytes: 3_000_000)
        do {
            try await s.office.app.waitUntil(timeout: 10, "a notification") { !Self.delivered($0).isEmpty }
            _ = try await s.office.app.command("superdrop.test.notification.decline")
            try await s.anna.app.waitUntil(timeout: 10, "Declined") { SuperDropSendTests.outgoing($0)["state"].string == "declined" }
            #expect(try await s.anna.sd()["outgoing"][0]["bytes"].int == 0)
            let end = try await s.office.app.state()
            #expect(Self.incoming(end)["state"].string == "declined" && Self.incoming(end)["bytes"].int == 0)
            #expect(s.office.downloadsListing().isEmpty)
            #expect(Self.delivered(end).isEmpty && Self.notes(end)["badge"].string == "")
            #expect(Self.answers(end).map { $0["outcome"].string } == ["decline"])
            #expect(end.feature("transfers")["questions"].array.isEmpty)
        } catch {
            await Self.quit(s.anna, s.office)
            throw error
        }
        await Self.quit(s.anna, s.office)
    }

    @Test("Answered in the app: the notification is taken away; an answer in it afterwards, or a double press, changes nothing")
    func oneQuestionOneAnswer() async throws {
        var net = try Net()
        defer { net.delete() }
        let s = try await Self.send(&net, name: "Once.zip", bytes: 1_000_000)
        do {
            try await s.office.app.waitUntil(timeout: 10, "a notification") { !Self.delivered($0).isEmpty }
            let id = try await Self.incoming(s.office.app.state())["transferID"].string ?? ""
            // the card on the map says no …
            try await s.office.app.click(identifier: "superdrop.question.map.decline")
            // … and the notification still on somebody's screen says yes, twice
            _ = try await s.office.app.command("superdrop.test.notification.accept")
            _ = try await s.office.app.command("superdrop.test.notification.accept")
            try await s.anna.app.waitUntil(timeout: 10, "Declined") { SuperDropSendTests.outgoing($0)["state"].string == "declined" }
            let end = try await s.office.app.state()
            #expect(Self.answers(end).count == 1, "one question, one answer: \(Self.answers(end))")
            #expect(Self.answers(end)[0]["via"].string == "card" && Self.answers(end)[0]["outcome"].string == "decline")
            #expect(Self.incoming(end)["state"].string == "declined")
            #expect(Self.delivered(end).isEmpty, "the notification was taken away when the card answered")
            #expect(Self.notes(end)["removed"].array.contains { $0.string == id })
            #expect(s.office.downloadsListing().isEmpty, "the late Accept received nothing")
            #expect(end.feature("transfers")["transfers"].array.isEmpty, "and began no transfer")
        } catch {
            await Self.quit(s.anna, s.office)
            throw error
        }
        await Self.quit(s.anna, s.office)
    }

    @Test("Answered in the transfers popover: the notification is taken away")
    func answeredInThePopover() async throws {
        var net = try Net()
        defer { net.delete() }
        let s = try await Self.send(&net, name: "Pop.zip", bytes: 800_000)
        do {
            try await s.office.app.waitUntil(timeout: 10, "a notification") { !Self.delivered($0).isEmpty }
            try await s.office.app.click(identifier: "toolbar.transfers.progress")
            try await s.office.app.waitUntil("the popover is open") { $0.feature("transfers")["popoverShown"].bool == true }
            try await s.office.app.click(identifier: "superdrop.question.popover.accept", target: "transfers")
            try await s.office.app.waitUntil(timeout: 20, "saved") { Self.incoming($0)["state"].string == "saved" }
            let end = try await s.office.app.state()
            #expect(Self.delivered(end).isEmpty)
            #expect(Self.answers(end).map { $0["via"].string } == ["popover"])
        } catch {
            await Self.quit(s.anna, s.office)
            throw error
        }
        await Self.quit(s.anna, s.office)
    }

    @Test("Nobody answers: the notification and the card go away by themselves, and the badge goes")
    func timeout() async throws {
        var net = try Net()
        defer { net.delete() }
        let s = try await Self.send(&net, name: "Late.txt", bytes: 10_000, b: ["SE_SUPERDROP_ANSWER_TIMEOUT_MS": "2500"])
        do {
            try await s.office.app.waitUntil(timeout: 10, "a notification") { !Self.delivered($0).isEmpty }
            #expect(try await Self.notes(s.office.app.state())["badge"].string == "1")
            try await s.office.app.waitUntil(timeout: 15, "timed out") { Self.incoming($0)["state"].string == "timedOut" }
            let end = try await s.office.app.state()
            #expect(Self.delivered(end).isEmpty, "the notification is gone with the question")
            #expect(Self.notes(end)["badge"].string == "")
            #expect(end.feature("transfers")["questions"].array.isEmpty)
            #expect(Self.answers(end).map { $0["outcome"].string } == ["expired"])
            // a tap on the old notification answers nothing
            _ = try await s.office.app.command("superdrop.test.notification.accept")
            #expect(try await Self.answers(s.office.app.state()).count == 1)
            #expect(s.office.downloadsListing().isEmpty)
        } catch {
            await Self.quit(s.anna, s.office)
            throw error
        }
        await Self.quit(s.anna, s.office)
    }

    @Test("The sender cancels before an answer: the notification and the card go away")
    func senderWithdraws() async throws {
        var net = try Net()
        defer { net.delete() }
        let s = try await Self.send(&net, name: "Oops.zip", bytes: 500_000)
        do {
            try await s.office.app.waitUntil(timeout: 10, "a notification") { !Self.delivered($0).isEmpty }
            try await s.anna.app.waitUntil(timeout: 10, "waiting") { SuperDropSendTests.outgoing($0)["state"].string == "waiting" }
            try await s.anna.app.click(identifier: "superdrop.cancel:\(s.officeID)")
            try await s.office.app.waitUntil(timeout: 10, "the question ended") { Self.incoming($0)["state"].string == "cancelled" }
            let end = try await s.office.app.state()
            #expect(Self.delivered(end).isEmpty && Self.notes(end)["badge"].string == "")
            #expect(Self.answers(end).map { $0["outcome"].string } == ["withdrawn"])
            #expect(end.feature("transfers")["questions"].array.isEmpty)
        } catch {
            await Self.quit(s.anna, s.office)
            throw error
        }
        await Self.quit(s.anna, s.office)
    }

    // MARK: no window

    @Test("No window open: Accept in the notification still receives; a notification says it arrived and Show opens Downloads with the file selected; a tap on a question opens the map")
    func noWindow() async throws {
        var net = try Net()
        defer { net.delete() }
        let s = try await Self.send(&net, name: "Away.pdf", bytes: 600_000)
        do {
            try await s.office.app.waitUntil(timeout: 10, "a notification") { !Self.delivered($0).isEmpty }
            try await closeEveryWindow(s.office)
            #expect(try await s.office.app.state().windows.isEmpty, "nothing open on this computer")

            // a tap on the question brings the map (and its card) back in a window
            _ = try await s.office.app.command("superdrop.test.notification.tap")
            try await s.office.app.waitUntil(timeout: 10, "a window with the map and the question") { $0.windows.count == 1 && $0.pane.viewMode == "superdrop" }
            #expect(try await s.office.app.waitForElement(timeout: 5, "the card") { $0.identifier == "superdrop.question.map.accept" }.enabled)
            #expect(try await Self.answers(s.office.app.state()).isEmpty, "a tap is not an answer")
            try await closeEveryWindow(s.office)

            _ = try await s.office.app.command("superdrop.test.notification.accept")
            try await s.office.app.waitUntil(timeout: 20, "saved with no window") { Self.incoming($0)["state"].string == "saved" }
            #expect(SuperDropSendTests.sha256(ofFileAt: s.office.home.path("Downloads/Away.pdf")) == s.file.sha)
            let state = try await s.office.app.state()
            #expect(state.windows.isEmpty, "answering did not bring a window up")
            let arrived = try #require(Self.delivered(state, category: "superdrop.received").first)
            #expect(arrived["title"].string == "Away.pdf arrived from “ANNA-MBP”")
            #expect(arrived["actions"].array.map { $0["id"].string } == ["show"])
            #expect(arrived["sound"].bool == false)
            #expect(Self.delivered(state).isEmpty, "the question's notification is gone")

            // Show: a window on Downloads with the file selected
            _ = try await s.office.app.command("superdrop.test.notification.show")
            try await s.office.app.waitUntil(timeout: 10, "a window on Downloads with the file selected") {
                $0.windows.count == 1 && $0.pane.path.hasSuffix("/Downloads") && $0.pane.selectedNames == ["Away.pdf"]
            }
        } catch {
            await Self.quit(s.anna, s.office)
            throw error
        }
        await Self.quit(s.anna, s.office)
    }

    @Test("The app in the background with a window open: the arrival is announced too; a file that could not be saved is told in words")
    func arrivalInTheBackground() async throws {
        var net = try Net()
        defer { net.delete() }
        let s = try await Self.send(&net, name: "Bg.zip", bytes: 400_000)
        do {
            try await s.office.app.waitUntil(timeout: 10, "a notification") { !Self.delivered($0).isEmpty }
            _ = try await s.office.app.command("superdrop.test.app-inactive")
            _ = try await s.office.app.command("superdrop.test.notification.accept")
            try await s.office.app.waitUntil(timeout: 20, "saved") { Self.incoming($0)["state"].string == "saved" }
            let state = try await s.office.app.state()
            #expect(Self.delivered(state, category: "superdrop.received").first?["title"].string == "Bg.zip arrived from “ANNA-MBP”")
            #expect(state.windows.count == 1, "the window was there all along")
        } catch {
            await Self.quit(s.anna, s.office)
            throw error
        }
        await Self.quit(s.anna, s.office)
    }

    func closeEveryWindow(_ computer: Computer) async throws {
        for _ in 0..<6 {
            if try await computer.app.state().windows.isEmpty { return }
            _ = try await computer.app.command("window.close")
            try await Task.sleep(for: .milliseconds(300))
        }
        try await computer.app.waitUntil("every window is closed") { $0.windows.isEmpty }
    }

    // MARK: notifications are off or not asked yet

    @Test("Notifications are off: nothing is posted, the card waits, the Dock badge says 1, and the map says why")
    func denied() async throws {
        var net = try Net()
        defer { net.delete() }
        let s = try await Self.send(&net, name: "Quiet.zip", bytes: 700_000, b: ["SE_SUPERDROP_NOTIFICATIONS": "denied"])
        do {
            try await s.office.app.waitUntil(timeout: 10, "asked") { Self.incoming($0)["state"].string == "asking" }
            let state = try await s.office.app.state()
            #expect(Self.notes(state)["authorization"].string == "denied")
            #expect(Self.delivered(state).isEmpty, "the system delivers nothing to an app that is not allowed")
            #expect(Self.notes(state)["badge"].string == "1", "the badge counts the question whether or not notifications are allowed")
            #expect(Self.notes(state)["lineKind"].string == "denied")
            let els = try await s.office.app.elements()
            #expect(els.contains { $0.identifier == "superdrop.question.map.accept" }, "the question waits in the app")
            #expect(els.text(identifier: "superdrop.notifications-line.text") == "Notifications are off for Super Explorer, so questions wait here.")
            // the button opens System Settings' notifications (recorded, never opened, under e2e)
            try await s.office.app.click(identifier: "superdrop.notifications-line.open-settings")
            try await s.office.app.waitUntil("recorded") { Self.notes($0)["settingsOpened"].int == 1 }
            try await s.office.app.screenshot("NB3-map-notifications-off")
            // an answer in the app clears the badge
            try await s.office.app.click(identifier: "superdrop.question.map.accept")
            try await s.office.app.waitUntil(timeout: 20, "saved") { Self.incoming($0)["state"].string == "saved" }
            #expect(try await Self.notes(s.office.app.state())["badge"].string == "")
            // the line goes when the person dismisses it, and stays gone after a relaunch
            try await s.office.app.click(identifier: "superdrop.notifications-line.dismiss")
            try await s.office.app.waitUntil("hidden") { Self.notes($0)["lineKind"].string == "none" }
        } catch {
            await Self.quit(s.anna, s.office)
            throw error
        }
        await Self.quit(s.anna, s.office)
    }

    @Test("Not asked yet: the map offers Allow Notifications, and the system is asked only when it is pressed")
    func notDetermined() async throws {
        var net = try Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, b: ["SE_SUPERDROP_NOTIFICATIONS": "notDetermined"])
        do {
            let state = try await office.app.state()
            #expect(Self.notes(state)["authorization"].string == "notDetermined")
            #expect(Self.notes(state)["requests"].int == 0, "never asked by surprise")
            #expect(Self.notes(state)["lineKind"].string == "allow")
            let els = try await office.app.elements()
            #expect(els.text(identifier: "superdrop.notifications-line.text") == "Answer from anywhere: get a notification when someone sends you files.")
            try await office.app.screenshot("NB3-map-allow-notifications")
            try await office.app.click(identifier: "superdrop.notifications-line.allow")
            try await office.app.waitUntil("asked and allowed") {
                Self.notes($0)["requests"].int == 1 && Self.notes($0)["authorization"].string == "allowed" && Self.notes($0)["lineKind"].string == "none"
            }
            // from now on a question is a notification
            let made = try SuperDropSendTests.makeFile(in: anna.home.path("Documents"), name: "Later.txt", bytes: 1000)
            try await SuperDropSendTests.send(from: anna, to: try await office.id(), file: made.path)
            try await office.app.waitUntil(timeout: 10, "a notification") { !Self.delivered($0).isEmpty }
        } catch {
            await Self.quit(anna, office)
            throw error
        }
        await Self.quit(anna, office)
    }

    @Test("Dismissing the line about notifications is remembered after a relaunch")
    func dismissedIsRemembered() async throws {
        var net = try Net()
        defer { net.delete() }
        var computer = try await net.launch("SOLO-MAC", appearance: .dark, env: ["SE_SUPERDROP_NOTIFICATIONS": "notDetermined"])
        do {
            try await computer.openMap()
            try await computer.app.waitUntil("the line is there") { Self.notes($0)["lineKind"].string == "allow" }
            try await computer.app.screenshot("NB3-map-allow-notifications-dark")
            try await computer.app.click(identifier: "superdrop.notifications-line.dismiss")
            try await computer.app.waitUntil("hidden") { Self.notes($0)["lineDismissed"].bool == true && Self.notes($0)["lineKind"].string == "none" }
            await computer.app.quit()
            let again = try await SuperExplorerApp.launch(
                startPath: computer.home.path, home: computer.home.path, userData: computer.userData.path, appearance: .dark,
                env: ["SE_SUPERDROP_NETWORK_DIR": net.folder.path, "SE_SUPERDROP_NAME": "SOLO-MAC", "SE_SUPERDROP_HARDWARE_ID": "HW-SOLO-MAC",
                    "SE_SUPERDROP_NOTIFICATIONS": "notDetermined"])
            computer = Computer(name: computer.name, app: again, home: computer.home, userData: computer.userData)
            try await computer.app.waitUntil(timeout: 10, "started again") { $0.feature("superdrop")["started"].bool == true }
            let state = try await computer.app.state()
            #expect(Self.notes(state)["lineDismissed"].bool == true)
            #expect(Self.notes(state)["lineKind"].string == "none")
        } catch {
            await computer.app.quit()
            throw error
        }
        await computer.app.quit()
    }
}
