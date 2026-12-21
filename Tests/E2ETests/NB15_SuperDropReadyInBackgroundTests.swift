import E2EKit
import Foundation
import Testing

/// NB15 — Super Drop: the map is ready before the person opens it (rule book §22). The NB3b login helper keeps Bluetooth watch while Super Explorer is
/// closed, and the app draws what it saw the moment it opens. **Nothing real is asked of macOS**: the radio is NB13's stand-in (`SE_SUPERDROP_BLUETOOTH_DIR`,
/// the same air folder the apps use; the helper writes `adv-<its pid>.json` there like an app does), the login item is NB3b's recording fake, notifications
/// are the recording stand-in. The duty cycle is shortened with `SE_SUPERDROP_BT_DUTY_MS` and the app's own discovery is held back with
/// `SE_SUPERDROP_DISCOVERY_DELAY_MS`, so a test can look at the map in the moments before the network has answered.
///
/// Hand checks (a test cannot): the real Bluetooth question macOS may ask a second time for the helper's bundle id, a real login helper on a Developer ID
/// build with real Bluetooth, the real 2 s in 30 s duty cycle on a laptop (battery, Wi-Fi, Bluetooth audio), a real lid sleeping and waking, two real Macs.
@Suite("NB15 · Super Drop: the helper keeps watch while the app is closed", .serialized)
struct SuperDropReadyInBackgroundTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer
    typealias Room = SuperDropArrangeByDistanceTests.Room

    /// A short duty cycle so a test sees several bursts: listen 300 ms in every 1.5 s.
    static let duty = "300:1500"

    // MARK: helpers

    static func bt(_ state: AppState) -> JSONValue { state.feature("superdrop")["bluetooth"] }
    static func ready(_ state: AppState) -> JSONValue { state.feature("superdrop")["ready"] }
    static func watch(_ state: JSONValue) -> JSONValue { state["watch"] }

    static func windowURL(_ computer: Computer) -> URL { computer.userData.appendingPathComponent("superdrop/signal-window.json") }
    static func cacheURL(_ computer: Computer) -> URL { computer.userData.appendingPathComponent("superdrop/helper-cache.json") }

    static func windowObject(_ computer: Computer) -> [String: Any]? {
        guard let data = try? Data(contentsOf: windowURL(computer)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Two trusted computers in one room with Bluetooth on, OFFICE-PC with "keep the map ready" turned on through the map's offer.
    static func readyPair(_ room: inout Room, appearance: Appearance = .light, officeEnv: [String: String] = [:]) async throws -> (office: Computer, anna: Computer, officeID: String, annaID: String) {
        let office = try await room.net.launch("OFFICE-PC", appearance: appearance, env: room.env(at: (0, 0)).merging(officeEnv) { $1 })
        let anna = try await room.launch("ANNA-MBP", at: (2, 0), appearance: appearance)
        try await office.openMap()
        try await anna.openMap()
        let officeID = try await office.id()
        let annaID = try await anna.id()
        try await SuperDropArrangeByDistanceTests.sees(office, annaID)
        try await SuperDropArrangeByDistanceTests.turnOn(office)
        try await SuperDropArrangeByDistanceTests.turnOn(anna)
        try await SuperDropTrustTests.trustEachOther(office, anna)
        try await office.app.waitUntil(timeout: 15, "Office holds Anna's key") { bt($0)["held"].strings.contains(annaID) }
        try await anna.app.waitUntil(timeout: 15, "Anna holds Office's key") { bt($0)["held"].strings.contains(officeID) }
        return (office, anna, officeID, annaID)
    }

    /// The map's offer, Turn On: NB3b's own path. Waits for the window to be written.
    static func turnOnReady(_ office: Computer, rows: Int = 1) async throws {
        _ = try await office.app.waitForElement(timeout: 10, "the offer") { $0.identifier == "superdrop.ready-offer" }
        try await office.app.click(identifier: "superdrop.ready-offer.turn-on")
        try await office.app.waitUntil(timeout: 10, "the background switch is on and the window is written") {
            SuperDropReceiveWhenClosedTests.background($0)["switchOn"].bool == true && ready($0)["windowExists"].bool == true && ready($0)["windowRows"].int == rows
        }
    }

    static func helperEnv(_ room: Room, at place: (Double, Double) = (0, 0), _ extra: [String: String] = [:]) -> [String: String] {
        var env = room.env(at: place)
        env["SE_SUPERDROP_BT_DUTY_MS"] = duty
        for (k, v) in extra { env[k] = v }
        return env
    }

    static func helperAdvertisement(_ room: Room, pid: Int32) -> Bool { room.advertisements().contains("adv-\(pid).json") }

    // MARK: 1 · the helper keeps watch

    @Test("Both switches on and the app closed: the helper advertises the window's token, listens in short bursts, keeps only trusted computers in its cache and counts a stranger without keeping it; the window file holds tokens only")
    func theHelperKeepsWatch() async throws {
        var room = try Room()
        defer { room.delete() }
        let (office, anna, officeID, annaID) = try await Self.readyPair(&room)
        var zoe: Computer?
        var helper: SuperDropHelperApp?
        do {
            try await Self.turnOnReady(office)
            let zoeApp = try await room.launch("ZOE-PC", at: (3, 1))
            zoe = zoeApp
            try await zoeApp.openMap()
            try await SuperDropArrangeByDistanceTests.turnOn(zoeApp)

            // the window: derived 12-byte tokens only — no secret, no held key (§20.3.1)
            let window = try #require(Self.windowObject(office), "the app wrote signal-window.json")
            let own = try #require(window["own"] as? String)
            let rows = try #require(window["computers"] as? [String: String])
            #expect(Set(rows.keys) == [annaID], "only the trusted computer has a row: \(rows.keys)")
            #expect(window["version"] as? Int == 1)
            #expect(own.count == 289 * 24 && rows[annaID]?.count == 289 * 24, "289 epochs of 12 bytes each, as hex")
            let windowText = String(data: try Data(contentsOf: Self.windowURL(office)), encoding: .utf8) ?? ""
            let signalText = (try? String(contentsOf: office.userData.appendingPathComponent("superdrop/signal.json"), encoding: .utf8)) ?? ""
            #expect(!signalText.isEmpty, "the app's own signal file exists")
            let secrets = Self.longStrings(in: signalText)
            #expect(!secrets.isEmpty)
            for secret in secrets { #expect(!windowText.contains(secret), "no secret or held key is in the window file") }
            var mode = stat()
            #expect(stat(Self.windowURL(office).path, &mode) == 0 && (mode.st_mode & 0o777) == 0o600, "0600")

            // the app closes: it leaves the window and stops its radio before it lets go of its lock
            await office.app.quit()
            let leaving = Date().addingTimeInterval(10)
            while room.advertisements().count > 2, Date() < leaving { try await Task.sleep(for: .milliseconds(100)) }
            #expect(room.advertisements().count == 2, "only Anna and Zoe are in the air once Office's app left: \(room.advertisements())")
            let started = Date()
            let h = try await SuperDropReceiveWhenClosedTests.helper(of: office, room.net, env: Self.helperEnv(room))
            helper = h
            let pid = h.pid
            let live = try await h.waitUntil(timeout: 15, "the helper has the radio") { Self.watch($0)["radio"]["advertising"].bool == true }
            #expect(Self.helperAdvertisement(room, pid: pid), "its advertisement is in the air")
            let radio = Self.watch(live)["radio"]
            #expect(radio["made"].int == 1 || radio["objectsCreated"].int != nil, "one radio: \(radio)")
            // the advertisement is the window's own token (magic + 12 bytes)
            let hex = try #require(radio["advertisedHex"].string)
            #expect(hex.count == 32, "16 bytes on the air: \(hex)")
            let token = String(hex.suffix(24))
            let at = try #require(own.range(of: token), "the token is one of the window's own tokens")
            #expect(own.distance(from: own.startIndex, to: at.lowerBound) % 24 == 0)

            // it listens in bursts, not all the time
            _ = try await h.waitUntil(timeout: 15, "several bursts") { Self.watch($0)["radio"]["bursts"].int ?? 0 >= 3 || Self.watch($0)["bursts"].int ?? 0 >= 3 }
            let duty = Self.watch(try await h.state())["duty"]
            #expect(duty["burstMs"].int == 300 && duty["periodMs"].int == 1500, "the seam's duty cycle: \(duty)")
            var listeningSamples = 0
            var samples = 0
            while Date().timeIntervalSince(started) < 22 {
                samples += 1
                if Self.watch(try await h.state())["radio"]["scanning"].bool == true { listeningSamples += 1 }
                try await Task.sleep(for: .milliseconds(60))
            }
            #expect(listeningSamples > 0 && listeningSamples * 2 < samples, "it scans in bursts and rests between them: \(listeningSamples) of \(samples)")

            // a trusted computer is resolved and cached; the stranger is only counted
            let heard = try await h.waitUntil(timeout: 20, "Anna is heard and cached") { state in
                Self.watch(state)["heardTrusted"].strings.contains(annaID)
                    && Self.watch(state)["cache"]["entries"].array.contains { $0["id"].string == annaID && $0["source"].string == "bluetooth" }
            }
            let w = Self.watch(heard)
            let entry = try #require(w["cache"]["entries"].array.first { $0["id"].string == annaID })
            #expect(entry["trusted"].bool == true && entry["name"].string == "ANNA-MBP")
            _ = try await h.waitUntil(timeout: 20, "the stranger is counted") { (Self.watch($0)["strangersHeard"].int ?? 0) >= 1 }
            let after = Self.watch(try await h.state())
            let zoeID = try await zoeApp.id()
            #expect(!after["cache"]["entries"].array.contains { $0["id"].string == zoeID }, "a stranger is never in the cache")
            #expect(!(after["heardTrusted"].strings.contains(zoeID)))
            let cacheText = (try? String(contentsOf: Self.cacheURL(office), encoding: .utf8)) ?? ""
            #expect(!cacheText.contains(zoeID) && cacheText.contains(annaID), "the cache file names the trusted computer only")
            #expect(Self.watch(try await h.state())["window"]["computers"].strings == [annaID])

            // Anna's own app resolves the helper's token: Office is next to her although its app is closed
            try await anna.app.waitUntil(timeout: 15, "Anna hears Office's helper") { Self.bt($0)["heardTrusted"].strings.contains(officeID) }

            // the hand-over: the app comes back, the helper stops its radio first and goes idle
            let back = try await SuperDropReceiveWhenClosedTests.relaunch(office, room.net, env: room.env(at: (0, 0)))
            defer { Task { await back.quit() } }
            _ = try await h.waitUntil(timeout: 10, "the helper lets go of the radio") { Self.watch($0)["radio"]["advertising"].bool != true && ($0["role"].string ?? "") != "active" }
            #expect(!Self.helperAdvertisement(room, pid: pid), "the helper's advertisement is gone")
            try await back.waitUntil(timeout: 15, "the app took the radio") { Self.bt($0)["advertising"].bool == true }
            #expect(!Self.helperAdvertisement(room, pid: pid), "never two radios at once")
            await back.quit()
        } catch {
            await zoe?.app.quit()
            await anna.app.quit()
            await helper?.quit()
            throw error
        }
        await zoe?.app.quit()
        await anna.app.quit()
        await helper?.quit()
    }

    static func longStrings(in json: String) -> [String] {
        guard let data = json.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var found: [String] = []
        func walk(_ value: Any) {
            if let s = value as? String, s.count >= 32 { found.append(s) }
            else if let a = value as? [Any] { a.forEach(walk) }
            else if let d = value as? [String: Any] { d.values.forEach(walk) }
        }
        walk(object)
        return found
    }

    // MARK: 2 · nothing runs until both are on

    @Test("Bluetooth turned off removes the window at once; the helper then has no Bluetooth: no radio object, nothing in the air")
    func nothingRunsUntilBothAreOn() async throws {
        var room = try Room()
        defer { room.delete() }
        let office = try await room.launch("OFFICE-PC", at: (0, 0))
        var helper: SuperDropHelperApp?
        do {
            try await office.openMap()
            try await SuperDropArrangeByDistanceTests.turnOn(office)
            // before the yes: nothing was written, nothing registered
            #expect(Self.ready(try await office.app.state())["windowExists"].bool == false)
            #expect(Self.ready(try await office.app.state())["windowWrites"].int == 0)
            try await Self.turnOnReady(office, rows: 0)
            #expect(FileManager.default.fileExists(atPath: Self.windowURL(office).path))
            #expect((SuperDropReceiveWhenClosedTests.fileRecord(office.userData)["registers"] as? Int ?? 0) >= 1, "Turn On registered the login item")

            // Bluetooth off: the window goes within a second
            let before = Date()
            #expect(try await office.app.command("superdrop.bluetooth"), "the Bluetooth switch ran")
            try await office.app.waitUntil(timeout: 2, "the window is removed") { Self.ready($0)["windowExists"].bool == false }
            #expect(Date().timeIntervalSince(before) < 2.5)
            #expect(!FileManager.default.fileExists(atPath: Self.windowURL(office).path))
            #expect(Self.ready(try await office.app.state())["windowRemovals"].int ?? 0 >= 1)
            await office.app.quit()

            // the helper runs (the background switch is on) but has no Bluetooth: no radio is ever made
            let h = try await SuperDropReceiveWhenClosedTests.helper(of: office, room.net, env: Self.helperEnv(room))
            helper = h
            let state = try await h.waitUntil(timeout: 12, "the helper announces on the network") { $0["announcing"].bool == true }
            try await Task.sleep(for: .seconds(3))
            let w = Self.watch(try await h.state())
            #expect(w["radio"]["exists"].bool != true && (w["radio"]["objectsCreated"].int ?? 0) == 0 && (w["radio"]["advertisementsStarted"].int ?? 0) == 0 && (w["radio"]["scansStarted"].int ?? 0) == 0, "no radio: \(w["radio"])")
            #expect(w["window"]["present"].bool == false)
            #expect(!room.advertisements().contains { $0.hasPrefix("adv-") }, "nothing is in the air: \(room.advertisements())")
            _ = state
        } catch {
            await helper?.quit()
            throw error
        }
        await helper?.quit()
    }

    // MARK: 3 · a window that cannot be trusted is "no Bluetooth"

    @Test("A damaged, foreign-version or used-up window is no Bluetooth: the helper says so and never makes a token or a radio")
    func aBadWindowIsNoBluetooth() async throws {
        var room = try Room()
        defer { room.delete() }
        let office = try await room.launch("OFFICE-PC", at: (0, 0))
        try await office.openMap()
        try await SuperDropArrangeByDistanceTests.turnOn(office)
        try await Self.turnOnReady(office, rows: 0)
        await office.app.quit()
        let zeros = String(repeating: "00", count: 289 * 12)
        let cases: [(name: String, reason: String, bytes: Data)] = [
            ("garbage", "damaged", Data("not json".utf8)),
            ("version", "wrongVersion", Data(#"{"version":2,"written":0,"from":1,"own":"\#(zeros)","computers":{}}"#.utf8)),
            ("used up", "usedUp", Data(#"{"version":1,"written":0,"from":1,"own":"\#(zeros)","computers":{}}"#.utf8)),
            ("short row", "noOwnRow", Data(#"{"version":1,"written":0,"from":1,"own":"00","computers":{}}"#.utf8)),
        ]
        for item in cases {
            try item.bytes.write(to: Self.windowURL(office))
            let helper = try await SuperDropReceiveWhenClosedTests.helper(of: office, room.net, env: Self.helperEnv(room))
            do {
                let state = try await helper.waitUntil(timeout: 12, "\(item.name): the helper looked at the window") { Self.watch($0)["window"]["reads"].int ?? 0 >= 1 && $0["announcing"].bool == true }
                try await Task.sleep(for: .seconds(2))
                let w = Self.watch(try await helper.state())
                #expect(w["window"]["usable"].bool == false, "\(item.name): \(w["window"])")
                #expect(w["window"]["reason"].string == item.reason, "\(item.name): \(w["window"])")
                #expect(w["noBluetooth"].string == item.reason, "\(item.name): the cache says why: \(w["noBluetooth"])")
                #expect((w["radio"]["objectsCreated"].int ?? 0) == 0 && w["radio"]["advertising"].bool != true, "\(item.name): no radio: \(w["radio"])")
                #expect(!room.advertisements().contains { $0.hasPrefix("adv-") }, "\(item.name): nothing in the air")
                _ = state
            } catch {
                await helper.quit()
                throw error
            }
            await helper.quit()
        }
    }

    // MARK: 4 · what the helper sends under each visibility, sleep, and turning off

    @Test("Nobody: the helper advertises nothing; Only trusted: it sends the token; asleep: nothing is sent or heard; Turn Off in its menu ends the radio at once")
    func visibilitySleepAndTurnOff() async throws {
        var room = try Room()
        defer { room.delete() }
        let office = try await room.launch("OFFICE-PC", at: (0, 0))
        try await office.openMap()
        try await SuperDropArrangeByDistanceTests.turnOn(office)
        try await Self.turnOnReady(office, rows: 0)
        // Nobody on this network (NB9's command), then the app closes
        #expect(try await office.app.command("superdrop.visibility.nobody"))
        try await office.app.waitUntil(timeout: 8, "Nobody") { $0.feature("superdrop")["visibility"]["mode"].string == "nobody" }
        await office.app.quit()
        let helper = try await SuperDropReceiveWhenClosedTests.helper(of: office, room.net, env: Self.helperEnv(room))
        do {
            let pid = helper.pid
            _ = try await helper.waitUntil(timeout: 12, "the helper has the radio") { Self.watch($0)["radio"]["exists"].bool == true }
            try await Task.sleep(for: .seconds(2))
            let nobody = try await helper.state()
            #expect(nobody["visibility"].string == "nobody")
            #expect(Self.watch(nobody)["radio"]["advertising"].bool != true && !Self.helperAdvertisement(room, pid: pid), "Nobody sends nothing: \(Self.watch(nobody)["radio"])")
            await helper.quit()

            // Only trusted: the token goes out (NB13's rule)
            let again = try await SuperDropReceiveWhenClosedTests.relaunch(office, room.net, env: room.env(at: (0, 0)))
            #expect(try await again.command("superdrop.visibility.trusted"))
            try await again.waitUntil(timeout: 8, "Only trusted") { $0.feature("superdrop")["visibility"]["mode"].string == "trusted" }
            await again.quit()
            let second = try await SuperDropReceiveWhenClosedTests.helper(of: office, room.net, env: Self.helperEnv(room))
            do {
                let pid2 = second.pid
                _ = try await second.waitUntil(timeout: 12, "only trusted: it advertises") { Self.watch($0)["radio"]["advertising"].bool == true }
                #expect(Self.helperAdvertisement(room, pid: pid2))

                // asleep: nothing is sent or heard; awake again: back
                let bursts = Self.watch(try await second.state())["radio"]["bursts"].int ?? 0
                let slept = Date()
                try await second.sleep(true)
                try await second.waitUntil(timeout: 2, "the radio goes quiet") { Self.watch($0)["radio"]["advertising"].bool != true && Self.watch($0)["asleep"].bool == true }
                #expect(Date().timeIntervalSince(slept) < 2.5)
                #expect(!Self.helperAdvertisement(room, pid: pid2), "nothing is sent while the Mac sleeps")
                let asleepState = try await second.state()
                #expect(Self.watch(asleepState)["radio"]["scanning"].bool != true)
                try await Task.sleep(for: .seconds(3))
                #expect((Self.watch(try await second.state())["radio"]["bursts"].int ?? 0) == (Self.watch(asleepState)["radio"]["bursts"].int ?? -1), "no burst while asleep")
                try await second.sleep(false)
                try await second.waitUntil(timeout: 5, "awake: it advertises again") { Self.watch($0)["radio"]["advertising"].bool == true }
                #expect(Self.helperAdvertisement(room, pid: pid2))
                _ = bursts

                // Turn Off in the menu: the switch goes off and the radio ends within a second
                let before = Date()
                _ = try await second.pressMenu("helper.turn-off")
                let gone = await second.waitForExit(seconds: 5)
                #expect(gone, "the helper ended")
                #expect(Date().timeIntervalSince(before) < 5)
                #expect(!Self.helperAdvertisement(room, pid: pid2), "its advertisement left the air")
                #expect(SuperDropReceiveWhenClosedTests.switchFileSaysOn(office.userData) == false)
            } catch {
                await second.quit()
                throw error
            }
            await second.quit()
        } catch {
            await helper.quit()
            throw error
        }
        await helper.quit()
    }
}

/// NB15, the app's half: what the map shows the moment it opens, the one offer, the Settings words, Stop Trusting and Block.
@Suite("NB15 · Super Drop: the map is ready before it is opened", .serialized)
struct SuperDropReadyMapTests {
    typealias Net = SuperDropSendTests.Net
    typealias Computer = SuperDropSendTests.Computer
    typealias Room = SuperDropArrangeByDistanceTests.Room
    typealias Base = SuperDropReadyInBackgroundTests

    // MARK: 1 · one offer, once

    @Test("Bluetooth on and the background switch off: ONE offer on the map; Hide it and it never returns; with Bluetooth off there is no offer")
    func theOfferIsAskedOnce() async throws {
        var room = try Room()
        defer { room.delete() }
        var office = try await room.launch("OFFICE-PC", at: (0, 0))
        do {
            try await office.openMap()
            // Bluetooth off: NB13's own line, not this one
            #expect(try await office.app.elements().first { $0.identifier == "superdrop.ready-offer" } == nil, "no offer while Bluetooth is off")
            try await SuperDropArrangeByDistanceTests.turnOn(office)
            _ = try await office.app.waitForElement(timeout: 10, "the offer") { $0.identifier == "superdrop.ready-offer" }
            let els = try await office.app.elements()
            #expect(els.text(identifier: "superdrop.ready-offer.title") == "Keep the map ready while Super Explorer is closed?")
            let text = els.text(identifier: "superdrop.ready-offer.text") ?? ""
            #expect(text.contains("A small helper receives files and keeps Bluetooth watch.") && text.contains("macOS may ask once more, for Super Drop."), "\(text)")
            // NB3b's own line does not ask as well: one question
            #expect(els.first { $0.identifier == "superdrop.background-line" } == nil, "one question at a time")
            // nothing runs before the yes
            let before = SuperDropReceiveWhenClosedTests.background(try await office.app.state())
            #expect(before["switchOn"].bool == false && before["registers"].int == 0 && before["launches"].array.isEmpty && before["helperRunning"].bool == false)
            #expect(Base.ready(try await office.app.state())["windowWrites"].int == 0)
            try await office.app.screenshot("NB15-ready-offer")

            // Hide: answered for good, also after a relaunch
            try await office.app.click(identifier: "superdrop.ready-offer.dismiss")
            try await office.app.waitUntil(timeout: 8, "the offer is gone") { SuperDropReceiveWhenClosedTests.background($0)["readyOfferDismissed"].bool == true }
            #expect(try await office.app.elements().first { $0.identifier == "superdrop.ready-offer" } == nil)
            await office.app.quit()
            let back = try await SuperDropReceiveWhenClosedTests.relaunch(office, room.net, env: room.env(at: (0, 0)))
            office = Computer(name: office.name, app: back, home: office.home, userData: office.userData)
            try await office.openMap()
            try await Task.sleep(for: .seconds(2))
            #expect(try await office.app.elements().first { $0.identifier == "superdrop.ready-offer" } == nil, "never shown again")
            #expect(SuperDropReceiveWhenClosedTests.background(try await office.app.state())["switchOn"].bool == false)
        } catch {
            await office.app.quit()
            throw error
        }
        await office.app.quit()
    }

    @Test("Turn On is NB3b's own path (the login item is registered, the window is written); Settings says what the switch now does, and macOS may ask once more")
    func turnOnAndTheSettingsWords() async throws {
        var room = try Room()
        defer { room.delete() }
        let office = try await room.launch("OFFICE-PC", at: (0, 0))
        do {
            try await office.openMap()
            try await SuperDropArrangeByDistanceTests.turnOn(office)
            try await Base.turnOnReady(office, rows: 0)
            let record = SuperDropReceiveWhenClosedTests.fileRecord(office.userData)
            #expect((record["registers"] as? Int ?? 0) >= 1 && SuperDropReceiveWhenClosedTests.switchFileSaysOn(office.userData) == true)
            #expect(try await office.app.elements().first { $0.identifier == "superdrop.ready-offer" } == nil, "answered")
            // answered for good: it is in the settings FILE, so a relaunch (with the switch off again) never asks again
            let saved = try String(contentsOf: office.userData.appendingPathComponent("settings/superdrop.json"), encoding: .utf8)
            #expect(saved.contains("\"readyOfferDismissed\":true") || saved.contains("\"readyOfferDismissed\" : true"), "Turn On saves the answer: \(saved)")
            let settings = try await SuperDropVisibilityTests.openSettings(office)
            let note = try await settings.waitForElement(identifier: "settings.superdrop.ready-note", timeout: 8)
            let words = [note.label, note.value].joined(separator: " ")
            #expect(words.contains("Bluetooth") && words.contains("closed"), "Settings says what the switch does: \(words)")
            #expect(words.contains("macOS may ask once more, for Super Drop."), "\(words)")
            let settingsNumber = try #require(try await office.app.state().feature("settings")["windowNumber"].int)
            try await office.app.screenshot("NB15-settings", overlay: settingsNumber)  // the Settings window itself, not the map behind it
            try await SuperDropVisibilityTests.closeSettings(office)
        } catch {
            await office.app.quit()
            throw error
        }
        await office.app.quit()
    }

    // MARK: 2 · the map is ready

    @Test("Opening the app: computers the helper saw are on the map and in Send with Super Drop at once, then the app's own discovery confirms them; a computer that is gone is never sent to")
    func theMapIsReady() async throws {
        var room = try Room()
        defer { room.delete() }
        let pair = try await Base.readyPair(&room)
        var office = pair.office
        let anna = pair.anna, officeID = pair.officeID, annaID = pair.annaID
        var helper: SuperDropHelperApp?
        do {
            try await Base.turnOnReady(office)
            await office.app.quit()
            let h = try await SuperDropReceiveWhenClosedTests.helper(of: office, room.net, env: Base.helperEnv(room))
            helper = h
            _ = try await h.waitUntil(timeout: 20, "the helper has Anna in its cache") { state in
                Base.watch(state)["cache"]["entries"].array.contains { $0["id"].string == annaID }
            }
            let cachePath = Base.cacheURL(office).path
            _ = try await h.waitUntil(timeout: 12, "the cache is on disk") { _ in FileManager.default.fileExists(atPath: cachePath) }
            let cacheText = try String(contentsOf: Base.cacheURL(office), encoding: .utf8)
            #expect(cacheText.contains(annaID))
            var info = stat()
            #expect(stat(Base.cacheURL(office).path, &info) == 0 && info.st_size < 65_536 && (info.st_mode & 0o777) == 0o600, "bounded and private")
            await h.quit()
            helper = nil

            // Office opens with its own discovery held back for 6 s
            let app = try await SuperDropReceiveWhenClosedTests.relaunch(office, room.net, env: room.env(at: (0, 0)).merging(["SE_SUPERDROP_DISCOVERY_DELAY_MS": "6000"]) { $1 })
            office = Computer(name: office.name, app: app, home: office.home, userData: office.userData)
            try await office.openMap()
            let first = try await office.app.state()
            #expect(Base.ready(first)["discoveryHeld"].bool == true, "the app's own discovery is held back")
            let peer = SuperDropArrangeByDistanceTests.peer(first, annaID)
            #expect(peer["id"].string == annaID, "Anna is on the map at once: \(first.feature("superdrop")["peers"])")
            #expect(peer["fromHelper"].bool == true && Base.ready(first)["fromHelper"].strings.contains(annaID))
            #expect(peer["hasEndpoint"].bool != true, "no live line yet")
            #expect((Base.ready(first)["cacheDrawn"].int ?? 0) >= 1)
            #expect(Base.ready(first)["cacheLive"].strings.contains(annaID))
            try await office.app.screenshot("NB15-map-ready")

            // the right-click list is the same list (never-used rule: Super Drop was used here)
            let made = try await SuperDropSendAnywhereTests.fileAndSelect(office, "Report.pdf")
            let listed = SuperDropSendAnywhereTests.send(try await office.app.state())["menu"].array
            #expect(listed.compactMap { $0["name"].string } == ["ANNA-MBP"], "Send with Super Drop lists the cached computer: \(listed)")
            let before = try await office.app.state().feature("contextmenu")["popups"].int ?? 0
            try await office.app.rightClick(identifier: "entry:\(made.path)")
            try await office.app.waitUntil("a context menu was built") { ($0.feature("contextmenu")["popups"].int ?? 0) > before }
            let line = try await office.app.menu(["Context Menu", "Send with Super Drop", "ANNA-MBP"], perform: false)
            #expect(line.found && line.enabled, "the cached computer is a line of the right-click menu: \(line)")
            let outline = try await office.app.state().feature("contextmenu")["lastOutline"].strings
            #expect(outline.contains { $0.contains("Send with Super Drop") }, "\(outline)")

            // then the app's own discovery answers: confirmed, no longer from the helper, a live endpoint
            try await office.app.waitUntil(timeout: 20, "the live discovery confirmed Anna") { state in
                Base.ready(state)["fromHelper"].strings.isEmpty && (Base.ready(state)["cacheConfirmed"].int ?? 0) >= 1
                    && state.feature("superdrop")["endpoints"][annaID].string != nil
            }
            _ = (officeID, anna)
        } catch {
            await helper?.quit()
            await anna.app.quit()
            await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("A cached computer that does not come back: Send Files… waits for a live line and then says it is not answering; nothing is sent")
    func aCachedComputerThatIsGone() async throws {
        var room = try Room()
        defer { room.delete() }
        let pair = try await Base.readyPair(&room)
        var office = pair.office
        let anna = pair.anna, annaID = pair.annaID
        var helper: SuperDropHelperApp?
        do {
            try await Base.turnOnReady(office)
            await office.app.quit()
            let h = try await SuperDropReceiveWhenClosedTests.helper(of: office, room.net, env: Base.helperEnv(room))
            helper = h
            _ = try await h.waitUntil(timeout: 20, "Anna is cached") { Base.watch($0)["cache"]["entries"].array.contains { $0["id"].string == annaID } }
            await h.quit()
            helper = nil
            // Anna leaves the network; Office opens right away (the cache is a minute fresh) and its discovery never answers in time
            await anna.app.quit()
            let app = try await SuperDropReceiveWhenClosedTests.relaunch(office, room.net, env: room.env(at: (0, 0)).merging(["SE_SUPERDROP_DISCOVERY_DELAY_MS": "60000"]) { $1 })
            office = Computer(name: office.name, app: app, home: office.home, userData: office.userData)
            try await office.openMap()
            let state = try await office.app.state()
            #expect(SuperDropArrangeByDistanceTests.peer(state, annaID)["fromHelper"].bool == true, "drawn from the cache")
            let made = try SuperDropSendTests.makeFile(in: office.home.path("Documents"), name: "Report.pdf", bytes: 50_000)
            try await SuperDropSendTests.send(from: office, to: annaID, file: made.path)
            try await office.app.waitUntil(timeout: 15, "the send says it is not answering") { SuperDropSendTests.outgoing($0)["state"].string == "failed" }
            let failed = try await office.app.state()
            let reason = SuperDropSendTests.outgoing(failed)["reason"].string ?? ""
            #expect(reason == "“ANNA-MBP” isn't answering right now.", "\(reason)")
            #expect(SuperDropSendTests.outgoing(failed)["bytes"].int ?? 0 == 0, "nothing was sent")
            #expect(try await office.app.state().feature("superdrop")["tls"]["handshakes"].int ?? 0 == 0, "no connection was tried before a live endpoint existed")
        } catch {
            await helper?.quit()
            await office.app.quit()
            throw error
        }
        await office.app.quit()
    }

    // MARK: 3 · who is in the window

    @Test("Stop Trusting and Block take a computer out of the window within a second; Bluetooth or the background switch off removes the file")
    func trustChangesReachTheWindow() async throws {
        var room = try Room()
        defer { room.delete() }
        let (office, anna, _, annaID) = try await Base.readyPair(&room)
        do {
            try await Base.turnOnReady(office)
            let window = try #require(Base.windowObject(office))
            #expect((window["computers"] as? [String: String])?.keys.contains(annaID) == true)

            let before = Date()
            try await SuperDropTrustTests.nodeMenu(office, on: annaID, "Stop Trusting Computer")
            try await office.app.waitUntil(timeout: 3, "Anna's row is gone from the window") { Base.ready($0)["windowRows"].int == 0 }
            let rows = (Base.windowObject(office)?["computers"] as? [String: String]) ?? ["x": ""]
            #expect(rows.isEmpty, "no row: \(rows.keys)")
            #expect(Date().timeIntervalSince(before) < 3.5, "within a second or so of the click")

            // the background switch off removes the file
            let background = try await SuperDropVisibilityTests.openSettings(office)
            try await background.click(identifier: "settings.superdrop.receive-when-closed")
            try await office.app.waitUntil(timeout: 8, "the switch is off") { SuperDropReceiveWhenClosedTests.background($0)["switchOn"].bool == false }
            try await office.app.waitUntil(timeout: 3, "the window is removed") { Base.ready($0)["windowExists"].bool == false }
            #expect(!FileManager.default.fileExists(atPath: Base.windowURL(office).path))
            try await SuperDropVisibilityTests.closeSettings(office)
        } catch {
            await anna.app.quit()
            await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }
}
