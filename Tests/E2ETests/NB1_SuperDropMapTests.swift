import CoreGraphics
import E2EKit
import Foundation
import Testing

/// NB1 — Super Drop: see the other computer on the map. Two or three real apps (each its own user data, its own "computer name",
/// its own hardware ID) find each other through a shared folder (`SE_SUPERDROP_NETWORK_DIR`): the same hello bytes through the same
/// decoder as Bonjour, but no system question is ever raised. The real Bonjour path is `RealBonjourTests`, opt-in.
@Suite("NB1 · Super Drop: the other computer on the map", .serialized)
struct SuperDropMapTests {
    /// One test "network" and the apps on it.
    struct Net {
        let folder: URL
        let home: Fixture
        init() throws {
            folder = URL(fileURLWithPath: "/private/tmp/se-superdrop-net-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            home = try Fixture.makeHome()
        }
        func delete() {
            try? FileManager.default.removeItem(at: folder)
            home.delete()
        }
        func env(name: String, hardware: String) -> [String: String] {
            ["SE_SUPERDROP_NETWORK_DIR": folder.path, "SE_SUPERDROP_NAME": name, "SE_SUPERDROP_HARDWARE_ID": hardware]
        }
        func launch(_ name: String, hardware: String? = nil, userData: URL, appearance: Appearance = .light) async throws -> SuperExplorerApp {
            try await SuperExplorerApp.launch(
                startPath: home.path, home: home.path, userData: userData.path, appearance: appearance,
                env: env(name: name, hardware: hardware ?? "HW-\(name)"))
        }
    }

    static func userData() throws -> URL { try N2_TabsAndWindowsTests.makeUserData() }

    static func openMap(_ app: SuperExplorerApp) async throws {
        try await app.click(identifier: "sidebar.superdrop")
        try await app.waitUntil(timeout: 8, "the map is open and running") {
            $0.pane.viewMode == "superdrop" && $0.feature("superdrop")["started"].bool == true && $0.feature("superdrop")["me"]["id"].string != nil
        }
    }

    static func peers(_ state: AppState) -> [JSONValue] { state.feature("superdrop")["peers"].array }

    @Test("The sidebar row opens a tab with this computer in the middle; ⇧⌘R finds it again; the tab and the window say Super Drop")
    func opensFromTheSidebarAndTheKeyboard() async throws {
        let net = try Net()
        let ud = try Self.userData()
        defer { net.delete(); try? FileManager.default.removeItem(at: ud) }
        let app = try await net.launch("STUDIO-MAC", userData: ud)
        do {
            // before anybody opened it: nothing runs, nothing is announced
            let before = try await app.state().feature("superdrop")
            #expect(before["started"].bool == false)
            #expect(before["advertising"].bool == false)
            #expect((try? FileManager.default.contentsOfDirectory(atPath: net.folder.path))?.isEmpty == true)
            #expect(try await app.state().tabCount == 1)

            try await Self.openMap(app)
            let state = try await app.state()
            #expect(state.tabCount == 2, "it opens in a tab of its own")
            #expect(state.focusedWindow?.title == "Super Drop")
            let sd = state.feature("superdrop")
            #expect(sd["transport"].string == "directory")
            #expect(sd["keyStore"].string == "file")
            #expect(sd["identityCreated"].bool == true)
            #expect(sd["me"]["name"].string == "STUDIO-MAC")
            #expect(sd["me"]["os"].string == "mac")
            #expect(sd["me"]["shortID"].string?.count == 8)
            #expect(sd["advertising"].bool == true && sd["browsing"].bool == true)
            #expect(sd["problem"].string == nil)

            // this computer is in the middle of the pane, with its name, "This Mac" and the short ID
            let els = try await app.elements()
            let me = try #require(els.first { $0.identifier == "superdrop.me" })
            let map = try #require(els.first { $0.identifier == "superdrop.map" })
            #expect(abs(me.frame.midX - map.frame.midX) < 4)
            #expect(me.label.contains("STUDIO-MAC") && me.label.contains(sd["me"]["shortID"].string ?? "?"))
            #expect(els.contains { $0.identifier == "superdrop.empty" }, "alone on the network the map says it is looking")
            // the tab strip's tab and the path bar are about Super Drop, not about a folder
            #expect(els.contains { $0.identifier == "sidebar.superdrop" })

            // ⇧⌘R in the map = focus: no second tab; from the file tab it comes back to the open one
            _ = try await app.key("shift+cmd+r")
            #expect(try await app.state().tabCount == 2)
            _ = try await app.key("ctrl+tab")
            try await app.waitUntil("the file tab shows") { $0.pane.viewMode != "superdrop" }
            _ = try await app.key("shift+cmd+r")
            try await app.waitUntil("the map is in front again") { $0.pane.viewMode == "superdrop" }
            #expect(try await app.state().tabCount == 2, "an open map is shown, not opened twice")

            // Go ▸ Super Drop is in the menu bar with the key
            let go = try #require(try await app.state().menu("Go"))
            let line = try #require(go.items.first { $0.title == "Super Drop" })
            #expect(line.key == "shift+cmd+r")
        } catch {
            await app.quit()
            throw error
        }
        await app.quit()
    }

    @Test("Another computer shows up on the map in two seconds with its name, system and ID, on both screens, and leaves when it quits")
    func twoComputersFindEachOther() async throws {
        let net = try Net()
        let udA = try Self.userData()
        let udB = try Self.userData()
        defer { net.delete(); try? FileManager.default.removeItem(at: udA); try? FileManager.default.removeItem(at: udB) }
        let a = try await net.launch("ANNA-MBP", userData: udA)
        let b = try await net.launch("OFFICE-PC", userData: udB)
        do {
            try await Self.openMap(a)
            let mine = try await a.state().feature("superdrop")["me"]["id"].string ?? ""
            #expect(try await Self.peers(a.state()).isEmpty)

            try await Self.openMap(b)
            let theirs = try await b.state().feature("superdrop")["me"]["id"].string ?? ""
            #expect(theirs != mine && !theirs.isEmpty)

            // B appears on A's map, within 2 s of B being there
            let began = Date()
            try await a.waitUntil(timeout: 2, interval: 0.05, "OFFICE-PC on Anna's map") { Self.peers($0).count == 1 }
            #expect(Date().timeIntervalSince(began) < 2)
            let peer = try #require(try await Self.peers(a.state()).first)
            #expect(peer["name"].string == "OFFICE-PC")
            #expect(peer["os"].string == "mac")
            #expect(peer["id"].string == theirs)
            #expect(peer["shortID"].string == String(theirs.prefix(8)))
            #expect(peer["slot"].int == 0)

            // and on the screen: a node with its name, system and short ID, with an identifier built from the ID
            let node = try await a.waitForElement(timeout: 4, "the node of OFFICE-PC") { $0.identifier == "superdrop.peer:\(theirs)" }
            #expect(node.label.contains("OFFICE-PC") && node.label.contains("Mac") && node.label.contains(String(theirs.prefix(8))))
            let me = try #require(try await a.element(identifier: "superdrop.me"))
            #expect(node.frame.midX != me.frame.midX || node.frame.midY != me.frame.midY)
            #expect(try await a.element(identifier: "superdrop.empty") == nil, "the empty state is gone")

            // A is on B's map too
            try await b.waitUntil(timeout: 4, "Anna's Mac on the other map") { Self.peers($0).first?["id"].string == mine }
            // a click selects the node (nothing is sent in NB1)
            try await a.click(identifier: "superdrop.peer:\(theirs)")
            try await a.waitUntil("the node is selected") { $0.feature("superdrop")["selected"].string == theirs }

            // B quits: its service goes, and it leaves A's map
            await b.quit()
            try await a.waitUntil(timeout: 6, "OFFICE-PC left the map") { Self.peers($0).isEmpty }
            try await a.waitUntil("the empty state is back") { $0.feature("superdrop")["selected"].string == nil }
            #expect(try await a.element(identifier: "superdrop.peer:\(theirs)") == nil)
        } catch {
            await a.quit()
            await b.quit()
            throw error
        }
        await a.quit()
    }

    @Test("The ID is the same after a restart with the same data; a copy on other hardware gets a new one; a bad shared name is not a computer")
    func theIDStaysAndAClonePartsWays() async throws {
        let net = try Net()
        let ud = try Self.userData()
        let udClone = try Self.userData()
        defer { net.delete(); try? FileManager.default.removeItem(at: ud); try? FileManager.default.removeItem(at: udClone) }

        let first = try await net.launch("ID-MAC", hardware: "HW-ONE", userData: ud)
        let before: String
        do {
            try await Self.openMap(first)
            let me = try await first.state().feature("superdrop")
            before = me["me"]["id"].string ?? ""
            #expect(me["identityCreated"].bool == true)
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()
        #expect(!before.isEmpty)

        // the same user data again: the app was used before, so it starts announcing at launch, with the same ID
        let again = try await net.launch("ID-MAC", hardware: "HW-ONE", userData: ud)
        do {
            try await again.waitUntil(timeout: 8, "it announces from launch") { $0.feature("superdrop")["started"].bool == true }
            let state = try await again.state().feature("superdrop")
            #expect(state["me"]["id"].string == before)
            #expect(state["identityCreated"].bool == false)
        } catch {
            await again.quit()
            throw error
        }
        await again.quit()

        // a copy of the identity file on other hardware = a clone: it makes its own key
        try FileManager.default.createDirectory(at: udClone.appendingPathComponent("superdrop"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: ud.appendingPathComponent("superdrop/identity.json"), to: udClone.appendingPathComponent("superdrop/identity.json"))
        let clone = try await net.launch("CLONE-MAC", hardware: "HW-TWO", userData: udClone)
        do {
            try await Self.openMap(clone)
            let state = try await clone.state().feature("superdrop")
            #expect(state["me"]["id"].string != before)
            #expect(state["identityCreated"].bool == true)
        } catch {
            await clone.quit()
            throw error
        }
        await clone.quit()

        // and the original machine, still itself
        let home = try await net.launch("ID-MAC", hardware: "HW-ONE", userData: ud)
        do {
            try await home.waitUntil(timeout: 8, "it announces again") { $0.feature("superdrop")["started"].bool == true }
            #expect(try await home.state().feature("superdrop")["me"]["id"].string == before)
        } catch {
            await home.quit()
            throw error
        }
        await home.quit()
    }

    @Test("A stored key that cannot be read is never replaced by a new one: Super Drop says it is off and why")
    func anUnreadableKeyIsLeftAlone() async throws {
        let net = try Net()
        let ud = try Self.userData()
        defer { net.delete(); try? FileManager.default.removeItem(at: ud) }
        let folder = ud.appendingPathComponent("superdrop")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("identity.json")
        // valid JSON, a hardware ID that matches, and a "private key" of 3 bytes: the entry is there but it is no key
        let damaged = #"{"privateKey":"AQID","hardwareID":"HW-BAD-KEY"}"#
        try Data(damaged.utf8).write(to: file)
        let app = try await net.launch("BAD-KEY-MAC", hardware: "HW-BAD-KEY", userData: ud)
        do {
            try await app.click(identifier: "sidebar.superdrop")
            try await app.waitUntil(timeout: 8, "Super Drop says why it is off") {
                $0.pane.viewMode == "superdrop" && $0.feature("superdrop")["problem"].string != nil
            }
            let state = try await app.state().feature("superdrop")
            #expect(state["started"].bool != true)
            #expect(state["me"]["id"].string == nil)
            #expect(try String(contentsOf: file, encoding: .utf8) == damaged, "the stored entry is untouched")
        } catch {
            await app.quit()
            throw error
        }
        await app.quit()
    }

    @Test("Records that are not Super Drop computers never reach the map; a damaged one is not one either")
    func strangersAreIgnored() async throws {
        let net = try Net()
        let ud = try Self.userData()
        defer { net.delete(); try? FileManager.default.removeItem(at: ud) }
        let app = try await net.launch("SOLO-MAC", userData: ud)
        do {
            try await Self.openMap(app)
            // a hello with no `id`, one with a lower-case id (both are TXT records, as real as the others) and a file that is no record at all
            func txt(_ entries: [String]) -> Data {
                var data = Data()
                for entry in entries { data.append(UInt8(entry.utf8.count)); data.append(contentsOf: Array(entry.utf8)) }
                return data
            }
            let records = [
                ("a", txt(["v=1", "n=No ID"])),
                ("b", txt(["v=1", "id=ngf6uy64-isruizr7-6fbjv2qq-qqw7e63l", "n=Lower"])),
                ("d", txt(["v=x", "id=NGF6UY64-ISRUIZR7-6FBJV2QQ-QQW7E63L", "n=Bad version"])),
            ]
            for (name, bytes) in records {
                let record: [String: Any] = ["txt": bytes.base64EncodedString(), "port": 0, "pid": Int(getpid())]
                try JSONSerialization.data(withJSONObject: record).write(to: net.folder.appendingPathComponent("\(name).json"))
            }
            try Data("not json".utf8).write(to: net.folder.appendingPathComponent("c.json"))
            try await Task.sleep(for: .seconds(2))  // nothing to wait FOR: give a wrong implementation the time to show them
            #expect(try await Self.peers(app.state()).isEmpty)
        } catch {
            await app.quit()
            throw error
        }
        await app.quit()
    }

    @Test("The map tab comes back after a relaunch, with the other computer still on it")
    func theTabReturns() async throws {
        let net = try Net()
        let udA = try Self.userData()
        let udB = try Self.userData()
        defer { net.delete(); try? FileManager.default.removeItem(at: udA); try? FileManager.default.removeItem(at: udB) }
        let b = try await net.launch("OFFICE-PC", userData: udB)
        var a = try await net.launch("ANNA-MBP", userData: udA)
        do {
            try await Self.openMap(b)
            try await Self.openMap(a)
            try await a.waitUntil(timeout: 4, "the other computer") { Self.peers($0).count == 1 }
            await a.quit()
            a = try await net.launch("ANNA-MBP", userData: udA)
            // the saved window comes back with its two tabs, the map showing
            try await a.waitUntil(timeout: 8, "the map is back") { $0.pane.viewMode == "superdrop" && $0.tabCount == 2 }
            try await a.waitUntil(timeout: 6, "and sees the other computer") { Self.peers($0).count == 1 }
            _ = try await a.waitForElement(timeout: 4, "this computer in the middle") { $0.identifier == "superdrop.me" }
        } catch {
            await a.quit()
            await b.quit()
            throw error
        }
        await a.quit()
        await b.quit()
    }

    @Test("The View and layout pull-down never offers or shows the map as a view: alone it shows no view, beside a file pane it follows that pane")
    func theViewPullDownIgnoresTheMap() async throws {
        let net = try Net()
        let ud = try Self.userData()
        defer { net.delete(); try? FileManager.default.removeItem(at: ud) }
        let app = try await net.launch("STUDIO-MAC", userData: ud)
        do {
            try await Self.openMap(app)
            let lines = try await app.viewLayoutMenu()
            #expect(!lines.contains { $0.localizedCaseInsensitiveContains("Super Drop") }, "no Super Drop line: \(lines)")
            let alone = try await app.state().feature("view-layout")
            #expect(alone["checkedViews"].strings.isEmpty, "a map alone in its tab is no file view: nothing is ticked")
            #expect(alone["symbol"].string != "dot.radiowaves.left.and.right", "the button never shows the map's glyph")
            #expect(alone["lines"].array.allSatisfy { $0["command"].string != "superdrop" && $0["symbol"].string != "dot.radiowaves.left.and.right" })

            // a file pane beside the map: the pull-down says and does what the file pane has
            try await app.chooseLayout("Split Right")
            try await app.waitUntil("two panes") { $0.feature("split")["paneCount"].int == 2 }
            let beside = try await app.state().feature("view-layout")
            #expect(beside["checkedViews"].strings == ["as List"], "the file pane's view is ticked: \(beside)")
            #expect(beside["symbol"].string == "list.bullet")
            try await app.chooseView("Gallery")
            try await app.waitUntil("the file pane shows the gallery") { state in
                state.windows.first?.tabs.first { $0.isActive }?.panes.contains { $0.viewMode == "gallery" } == true
            }
            #expect(try await app.state().feature("view-layout")["checkedViews"].strings == ["as Gallery"])
            let panes = try #require(try await app.state().windows.first?.tabs.first { $0.isActive }?.panes)
            #expect(panes.contains { $0.viewMode == "superdrop" }, "the map is still there, and still no view of the file pane's")
        } catch {
            await app.quit()
            throw error
        }
        await app.quit()
    }

    @Test("Pictures: three computers on the map, light, dark, and alone")
    func pictures() async throws {
        let net = try Net()
        let udA = try Self.userData()
        let udB = try Self.userData()
        let udC = try Self.userData()
        defer {
            net.delete()
            for ud in [udA, udB, udC] { try? FileManager.default.removeItem(at: ud) }
        }
        let a = try await net.launch("Anna’s MacBook Pro", userData: udA)
        var b: SuperExplorerApp?
        var c: SuperExplorerApp?
        do {
            try await a.setFrame(CGRect(x: 60, y: 60, width: 1100, height: 760))
            try await Self.openMap(a)
            try await a.waitUntil("alone") { $0.feature("superdrop")["browsing"].bool == true }
            _ = try await a.screenshot("NB1-superdrop-empty")

            b = try await net.launch("OFFICE-PC", userData: udB)
            c = try await net.launch("Studio Mac mini", userData: udC)
            try await Self.openMap(b!)
            try await Self.openMap(c!)
            try await a.waitUntil(timeout: 4, "both on the map") { Self.peers($0).count == 2 }
            try await Task.sleep(for: .milliseconds(600))  // the nodes' arrival animation
            // the first two computers sit on opposite sides of me, and every node and its words are inside the pane
            let els = try await a.elements()
            let map = try #require(els.first { $0.identifier == "superdrop.map" })
            let me = try #require(els.first { $0.identifier == "superdrop.me" })
            let nodes = els.filter { ($0.identifier ?? "").hasPrefix("superdrop.peer:") }
            #expect(nodes.count == 2)
            #expect(Set(nodes.map { $0.frame.midX < me.frame.midX }).count == 2, "one on my left, one on my right: \(nodes.map(\.frame))")
            for node in nodes + [me] {
                #expect(node.frame.minX >= map.frame.minX && node.frame.maxX <= map.frame.maxX, "\(node.identifier ?? "") inside the pane, sideways")
                #expect(node.frame.minY >= map.frame.minY && node.frame.maxY <= map.frame.maxY, "\(node.identifier ?? "") inside the pane, up and down")
            }
            _ = try await a.screenshot("NB1-superdrop-map")
            // the same map in dark: the app is pinned to an appearance when it starts, so Anna's Mac starts again (the others stay)
            await a.quit()
            let dark = try await net.launch("Anna’s MacBook Pro", userData: udA, appearance: .dark)
            do {
                try await dark.setFrame(CGRect(x: 60, y: 60, width: 1100, height: 760))
                try await dark.waitUntil(timeout: 8, "the map is back, with both") { $0.pane.viewMode == "superdrop" && Self.peers($0).count == 2 }
                try await Task.sleep(for: .milliseconds(600))
                _ = try await dark.screenshot("NB1-superdrop-map-dark")
            } catch {
                await dark.quit(); await b?.quit(); await c?.quit()
                throw error
            }
            await dark.quit(); await b?.quit(); await c?.quit()
            return
        } catch {
            await a.quit(); await b?.quit(); await c?.quit()
            throw error
        }
        await a.quit(); await b?.quit(); await c?.quit()
    }
}

/// The real Network.framework path (Bonjour advertise + browse). **Opt-in**: macOS may ask the person at the keyboard for Local Network
/// access the first time a copy of the app does this (TN3179), and a test must never put that question on somebody's screen. Run it by hand
/// with `SE_E2E_REAL_BONJOUR=1 swift test --skip-build --filter NB1_SuperDropRealBonjourTests`; without the variable it is skipped.
@Suite("NB1 · Super Drop over real Bonjour (opt-in)", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["SE_E2E_REAL_BONJOUR"] == "1", "needs SE_E2E_REAL_BONJOUR=1: it may raise the Local Network question"))
struct NB1_SuperDropRealBonjourTests {
    @Test("Two apps on this Mac find each other through the system's Bonjour and the one that quits leaves the map")
    func realBonjour() async throws {
        let home = try Fixture.makeHome()
        let udA = try SuperDropMapTests.userData()
        let udB = try SuperDropMapTests.userData()
        defer { home.delete(); try? FileManager.default.removeItem(at: udA); try? FileManager.default.removeItem(at: udB) }
        func launch(_ name: String, _ ud: URL) async throws -> SuperExplorerApp {
            try await SuperExplorerApp.launch(
                startPath: home.path, home: home.path, userData: ud.path,
                env: ["SE_E2E_REAL_BONJOUR": "1", "SE_SUPERDROP_NAME": name, "SE_SUPERDROP_HARDWARE_ID": "HW-\(name)"])
        }
        let a = try await launch("BONJOUR-A", udA)
        let b = try await launch("BONJOUR-B", udB)
        do {
            try await SuperDropMapTests.openMap(a)
            try await SuperDropMapTests.openMap(b)
            #expect(try await a.state().feature("superdrop")["transport"].string == "bonjour")
            try await a.waitUntil(timeout: 20, "BONJOUR-B on A's map through real Bonjour") { SuperDropMapTests.peers($0).count == 1 }
            #expect(try await SuperDropMapTests.peers(a.state()).first?["name"].string == "BONJOUR-B")
            await b.quit()
            try await a.waitUntil(timeout: 30, "BONJOUR-B left") { SuperDropMapTests.peers($0).isEmpty }
        } catch {
            let state = try? await a.state().feature("superdrop")
            await a.quit(); await b.quit()
            Issue.record("state of A: \(String(describing: state))")
            throw error
        }
        await a.quit()
    }
}
