import AppKit
import SuperExplorerCore
import SwiftUI

/// Super Drop (NB1): the other computers on your network, on a map with yours in the middle. The rules — the hello, the ID, the pictures,
/// the places — are the rule book's (`docs/superdrop/RULEBOOK.md`) and Core's `SuperDrop/`; this is the Mac's side of them.
final class SuperDropFeature: Feature {
    /// The tab's, the row's and the path bar's symbol.
    static let symbol = "dot.radiowaves.left.and.right"

    override class func register(in app: AppRegistry) {
        SuperDropNamesWindow.register()
        app.addView(
            ViewContribution(
                id: PaneViewMode.superDrop, order: 95, label: String(localized: "Super Drop"), symbol: symbol,
                factory: { SuperDropMapViewController(context: $0) }, hidesPreviewPane: true, isHidden: true))
        // a pane that shows the map lists no folder: nothing is read or watched for it
        PaneEntrySources.shared.register(id: "superdrop") { pane in pane.isSuperDrop ? PaneEntrySources.Result(entries: []) : nil }

        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "superdrop", order: 11, title: nil,
                content: .items { ctx in
                    [
                        SidebarItem(
                            id: "superdrop", title: String(localized: "Super Drop"), symbol: symbol, accessibilityID: "sidebar.superdrop",
                            activate: { SuperDropActions.open(in: $0) },
                            help: String(localized: "See the other computers on your network"),
                            isCurrent: ctx.model.activePane.isSuperDrop)
                    ]
                }))

        app.commands.add(
            Command(
                id: "superdrop.open", order: 470, title: String(localized: "Super Drop"), keys: KeyChord("shift+cmd+r"),
                menu: .go(60, order: 1), symbol: symbol, runWithoutWindow: { SuperDropActions.open(in: nil) },
                run: { SuperDropActions.open(in: $0.window) }))

        // File ▸ Send Files with Super Drop… — enabled while a computer on the map is picked (the map's own button does the same)
        app.commands.add(
            Command(
                id: "superdrop.send-file", order: 471, title: String(localized: "Send Files with Super Drop…"), menu: .file(46, order: 1),
                symbol: symbol,
                when: { _ in SuperDropService.shared.selected.map { id in SuperDropService.shared.peers.first { $0.id == id }?.isOffline == false && SuperDropService.shared.incompatibility(of: id) == nil } ?? false },
                run: { _ in if let id = SuperDropService.shared.selected { SuperDropSend.choose(for: id) } }))

        // NB14 (rule book §21): share a Wi-Fi with the trusted computer picked on the map, shown "On another network". Nowhere else.
        app.commands.add(
            Command(
                id: "superdrop.share-wifi", order: 481, title: String(localized: "Share Wi-Fi with Computer…"), menu: .file(46, order: 6), symbol: "wifi",
                when: { _ in SuperDropService.shared.selected.map { SuperDropShareCenter.shared.canShare(to: $0) } ?? false },
                menuHidden: { _ in !SuperDropService.shared.isInUse },  // NB11's rule: no new line for a person who never used Super Drop
                run: { _ in if let id = SuperDropService.shared.selected { SuperDropShareCenter.shared.beginShare(to: id) } }))

        // NB7 (rule book §14): trust or block the computer picked on the map; the node's menu and Settings run the same code
        func picked(_ test: (SuperDropTrust, SuperDropID) -> Bool) -> Bool {
            guard let id = SuperDropService.shared.selected else { return false }
            return test(SuperDropTrust.shared, id)
        }
        let trustCommands: [(String, Int, String, Int, (SuperDropTrust, SuperDropID) -> Bool, (SuperDropTrust, SuperDropID) -> Void)] = [
            ("superdrop.trust", 2, String(localized: "Trust Computer with Super Drop…"), 482, { !$0.isTrusted($1) && !$0.isBlocked($1) }, { $0.startTrusting($1) }),
            ("superdrop.stop-trusting", 3, String(localized: "Stop Trusting Computer"), 483, { $0.isTrusted($1) }, { $0.stopTrusting($1) }),
            ("superdrop.block", 4, String(localized: "Block Computer with Super Drop"), 484, { !$0.isBlocked($1) }, { $0.blockComputer($1) }),
            ("superdrop.unblock", 5, String(localized: "Unblock Computer"), 485, { $0.isBlocked($1) }, { $0.unblock($1) }),
        ]
        for item in trustCommands {
            app.commands.add(
                Command(
                    id: item.0, order: item.3, title: item.2, menu: .file(46, order: item.1), symbol: item.0 == "superdrop.trust" ? "checkmark.seal" : nil,
                    when: { _ in picked(item.4) }, run: { _ in if let id = SuperDropService.shared.selected { item.5(SuperDropTrust.shared, id) } }))
        }
        // NB9 (rule book §16): who can see this Mac, and "Accept without asking" for the computer picked on the map. Settings and the node's menu run the same code.
        for (index, mode) in SuperDropVisibility.allCases.enumerated() {
            app.commands.add(
                Command(
                    id: "superdrop.visibility.\(mode.rawValue)", order: 488 + index, title: mode.choiceText, menu: .file(47, order: index + 1),
                    checked: { _ in SuperDropVisibilityCenter.shared.mode == mode && !SuperDropVisibilityCenter.shared.isNew },
                    runWithoutWindow: { SuperDropVisibilityCenter.shared.choose(mode) }, run: { _ in SuperDropVisibilityCenter.shared.choose(mode) }))
        }
        app.commands.add(
            Command(
                id: "superdrop.accept-without-asking", order: 492, title: String(localized: "Accept Files from This Computer without Asking"), menu: .file(46, order: 6),
                when: { _ in picked { $0.isTrusted($1) } },
                checked: { _ in picked { $0.book.trustedEntry($1)?.acceptWithoutAsking == true } },
                run: { _ in
                    guard let id = SuperDropService.shared.selected else { return }
                    let trust = SuperDropTrust.shared
                    trust.setAcceptWithoutAsking(id, trust.book.trustedEntry(id)?.acceptWithoutAsking != true)
                }))
        // NB10 (rule book §17.4): move the picked computer one step. ⌥⇧ + an arrow, taken by the KeyRouter (`extraKeys`, never while a text is
        // edited) and not as a menu key equivalent, which would take ⌥⇧← (select by word) from every text field; the lines name the chord in their title.
        let steps: [(SuperDropArrange.Step, String, String)] = [
            (.left, "left", "⌥⇧←"), (.right, "right", "⌥⇧→"), (.up, "up", "⌥⇧↑"), (.down, "down", "⌥⇧↓"), (.closer, "", ""), (.farther, "", ""),
        ]
        for (index, item) in steps.enumerated() {
            var command = Command(
                id: "superdrop.move-\(String(describing: item.0))", order: 495 + index,
                title: item.2.isEmpty ? item.0.title : "\(item.0.title)  (\(item.2))", menu: .file(48, order: index + 1),
                when: { ctx in ctx.pane.isSuperDrop && picked { _, id in SuperDropService.shared.peers.contains { $0.id == id && !$0.isOffline } } },
                run: { _ in if let id = SuperDropService.shared.selected { SuperDropArrange.move(id, item.0) } })
            if !item.1.isEmpty { if let chord = KeyChord("opt+shift+\(item.1)") { command.extraKeys = [chord] } }
            app.commands.add(command)
        }
        app.commands.add(
            Command(
                id: "superdrop.reset-arrangement", order: 501, title: String(localized: "Reset Super Drop Arrangement…"), menu: .file(48, order: 7),
                when: { _ in SuperDropService.shared.hasHandPlaced }, run: { _ in SuperDropArrange.askReset() }))
        // the Map | List choice (View ▸), also the switch above the computers
        for list in [true, false] {
            app.commands.add(
                Command(
                    id: list ? "superdrop.show-list" : "superdrop.show-map", order: list ? 503 : 504,
                    title: list ? String(localized: "Show Super Drop as List") : String(localized: "Show Super Drop as Map"),
                    menu: .view(46, order: list ? 1 : 2),
                    when: { ctx in ctx.pane.isSuperDrop && (SuperDropViewChoice.shared.showsList != list || SuperDropHistoryPage.shared.isShown) },
                    run: { _ in
                        SuperDropHistoryPage.shared.isShown = false  // NB11: leaving the history page
                        SuperDropViewChoice.shared.set(list: list)
                    }))
        }
        // NB13 (rule book §20): Bluetooth is off until the person turns it on; Arrange by Distance is the map's own choice (remembered)
        app.commands.add(
            Command(
                id: "superdrop.bluetooth", order: 550, title: String(localized: "Use Bluetooth to Arrange the Super Drop Map"), menu: .file(47, order: 10),
                symbol: "dot.radiowaves.left.and.right", checked: { _ in SuperDropBluetoothCenter.shared.enabled },
                // NB11's rule: a person who never used Super Drop sees no new line anywhere outside the map (Settings ▸ Super Drop stays reachable)
                menuHidden: { _ in !SuperDropService.shared.isInUse },
                runWithoutWindow: { SuperDropBluetoothCenter.shared.setEnabled(!SuperDropBluetoothCenter.shared.enabled) },
                run: { _ in SuperDropBluetoothCenter.shared.setEnabled(!SuperDropBluetoothCenter.shared.enabled) }))
        app.commands.add(
            Command(
                id: "superdrop.arrange-by-distance", order: 551, title: String(localized: "Arrange Super Drop by Distance"), menu: .view(46, order: 4),
                symbol: "scope",
                when: { ctx in ctx.pane.isSuperDrop && SuperDropBluetoothCenter.shared.enabled },
                checked: { _ in SuperDropBluetoothCenter.shared.arrangeByDistance },
                menuHidden: { _ in !SuperDropService.shared.isInUse },
                run: { _ in SuperDropBluetoothCenter.shared.setArrangeByDistance(!SuperDropBluetoothCenter.shared.arrangeByDistance) }))
        // NB12 (rule book §19): the checklist ("Why Can't I See a Computer?") and the typed address
        app.commands.add(
            Command(
                id: "superdrop.diagnose", order: 507, title: String(localized: "Why Can’t I See a Computer?"), menu: .go(60, order: 2),
                runWithoutWindow: { SuperDropActions.open(in: nil); SuperDropWhyModel.shared.open() },
                run: { ctx in
                    SuperDropActions.open(in: ctx.window)
                    SuperDropWhyModel.shared.open()
                }))
        app.commands.add(
            Command(
                id: "superdrop.connect", order: 508, title: String(localized: "Connect to Computer by Address…"), menu: .file(49, order: 1),
                symbol: "network",
                run: { _ in SuperDropConnect.begin() }))
        if AppServices.shared.environment.isE2E {
            // NB13: let time pass for the signal's epochs (`{"seconds": 900}` in `<SE_USER_DATA>/e2e-superdrop-clock.json`, read once)
            app.commands.add(
                Command(
                    id: "superdrop.test.bluetooth-clock", order: 552, title: "Super Drop: move the Bluetooth clock",
                    runWithoutWindow: { SuperDropProbe.moveBluetoothClock() }, run: { _ in SuperDropProbe.moveBluetoothClock() }))
        }
        if AppServices.shared.environment.isE2E {
            // a sheet's field is typed by the driver in the tests of the sheet; every other test gives the address in a file (`{"address": "…"}`), read once
            app.commands.add(
                Command(
                    id: "superdrop.test.connect-to", order: 509, title: "Super Drop: connect to the address in the file",
                    run: { _ in
                        let url = AppServices.shared.environment.userData.appendingPathComponent("e2e-superdrop-connect.json")
                        guard let data = try? Data(contentsOf: url), let job = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let text = job["address"] as? String else { return }
                        try? FileManager.default.removeItem(at: url)
                        SuperDropService.shared.start()
                        SuperDropConnect.shared.attempt(text)
                    }))
        }
        if AppServices.shared.environment.isE2E {
            // the network the Mac is on is a file under e2e (the app, its helper and the test agree through it); this reads it again, as a change of the path would
            // a stranger that already knew where a hidden computer is (rule book §16.4): asks it anyway, with the file in <userData>/e2e-superdrop-ask.json
            let askHidden: @MainActor () -> Void = {
                let url = AppServices.shared.environment.userData.appendingPathComponent("e2e-superdrop-ask.json")
                guard let data = try? Data(contentsOf: url), let job = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let path = job["path"] as? String,
                    let target = SuperDropService.shared.hiddenForTests.values.first
                else { return }
                try? FileManager.default.removeItem(at: url)
                SuperDropExchanges.shared.send(files: [URL(fileURLWithPath: path)], to: SuperDropPeer(hello: target.hello, slot: 0), endpoint: target.endpoint, service: SuperDropService.shared)
            }
            var ask = Command(id: "superdrop.test.ask-hidden", order: 494, title: "Super Drop: ask a computer that is not drawn", run: { _ in askHidden() })
            ask.runWithoutWindow = { askHidden() }
            app.commands.add(ask)
            var command = Command(id: "superdrop.test.network-refresh", order: 493, title: "Super Drop: read the network again", run: { _ in SuperDropVisibilityCenter.shared.networkMayHaveChanged(delay: .milliseconds(1)) })
            command.runWithoutWindow = { SuperDropVisibilityCenter.shared.networkMayHaveChanged(delay: .milliseconds(1)) }
            app.commands.add(command)
        }
        if AppServices.shared.environment.isE2E {
            // what a click on They match / They don't match does, for the newest pairing that waits for the person
            for (id, ok) in [("superdrop.test.pair-match", true), ("superdrop.test.pair-no-match", false)] {
                var command = Command(id: id, order: 486, title: ok ? "Super Drop: They match" : "Super Drop: They don't match", run: { _ in SuperDropTrust.shared.pressNewest(ok) })
                command.runWithoutWindow = { SuperDropTrust.shared.pressNewest(ok) }
                app.commands.add(command)
            }
        }

        // the two answers a test gives to the question that was asked last (a real click on the card does the same)
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(
                    id: "superdrop.test.accept", order: 472, title: "Accept the Super Drop question",
                    when: { _ in !SuperDropExchanges.shared.asking.isEmpty }, run: { _ in SuperDropExchanges.shared.asking.last?.accept(via: .test) }))
            app.commands.add(
                Command(
                    id: "superdrop.test.decline", order: 473, title: "Decline the Super Drop question",
                    when: { _ in !SuperDropExchanges.shared.asking.isEmpty }, run: { _ in SuperDropExchanges.shared.asking.last?.decline(via: .test) }))
        }

        // NB6 (tests only): the cable is pulled and plugged in again, the Mac sleeps and wakes, the network changes
        if AppServices.shared.environment.isE2E {
            app.commands.add(Command(id: "superdrop.test.cut-line", order: 474, title: "Super Drop: cut every line", runWithoutWindow: { SuperDropExchanges.shared.cutLine() }, run: { _ in SuperDropExchanges.shared.cutLine() }))
            app.commands.add(Command(id: "superdrop.test.restore-line", order: 475, title: "Super Drop: lines may come up again", runWithoutWindow: { SuperDropExchanges.shared.restoreLine() }, run: { _ in SuperDropExchanges.shared.restoreLine() }))
            app.commands.add(Command(id: "superdrop.test.wake", order: 476, title: "Super Drop: the Mac woke up", runWithoutWindow: { SuperDropExchanges.shared.postWake() }, run: { _ in SuperDropExchanges.shared.postWake() }))
            app.commands.add(Command(id: "superdrop.test.network-change", order: 477, title: "Super Drop: the network changed", runWithoutWindow: { SuperDropExchanges.shared.postNetworkChange() }, run: { _ in SuperDropExchanges.shared.postNetworkChange() }))
        }

        // NB8 (tests only): a cable is plugged in or pulled out of THIS computer's announcement (rule book §15.1); a road is a listener of its own
        if AppServices.shared.environment.isE2E {
            for kind in [SuperDropRoadKind.cable, .wifi] {
                for plugged in [true, false] {
                    let id = "superdrop.test.\(plugged ? "add" : "remove")-road.\(kind.token)"
                    let action: @MainActor @Sendable () -> Void = { SuperDropService.shared.testRoad(kind, plugged: plugged) }
                    app.commands.add(Command(id: id, order: 478, title: "Super Drop: \(plugged ? "plug in" : "pull out") \(kind.token)", runWithoutWindow: action, run: { _ in action() }))
                }
            }
        }

        // NB3b: the app's lock first (the login helper goes quiet), before anything announces; Settings ▸ Super Drop has the switch
        SuperDropBackground.shared.start()
        app.settingsPanes.add(
            SettingsPaneContribution(
                id: SuperDropBackground.paneID, order: 60, title: String(localized: "Super Drop"), symbol: symbol,
                view: { AnyView(SuperDropSettingsView()) }, willShow: { SuperDropBackground.shared.refresh() }))
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(
                    id: "superdrop.test.background-turn-off", order: 481, title: "Super Drop: turn Receive when closed off",
                    run: { _ in SuperDropBackground.shared.set(false) }))
        }

        // NB3: the notifications — the delegate is set and the categories are made now, before the first window
        SuperDropNotifications.shared.start()
        if AppServices.shared.environment.isE2E {
            // what a press in the system's banner does, delivered through the same entry the real delegate calls (`handle`), also with no window open
            func press(_ action: SuperDropNotificationResponse.Action, category: String) {
                let center = SuperDropNotifications.shared
                guard let content = center.newest(category: category) else { return }
                center.handle(center.response(action, on: content))
            }
            let question = SuperDropNotificationCategory.question
            let received = SuperDropNotificationCategory.received
            let presses: [(String, String, SuperDropNotificationResponse.Action, String)] = [
                ("accept", "Accept in the newest Super Drop notification", .accept, question),
                ("decline", "Decline in the newest Super Drop notification", .decline, question),
                ("tap", "Click the newest Super Drop question notification", .tap, question),
                ("show", "Press Show in the newest Super Drop arrival notification", .show, received),
                ("wifi-join", "Join in the newest Super Drop Wi-Fi notification", .accept, SuperDropNotificationCategory.wifi),
                ("wifi-not-now", "Not Now in the newest Super Drop Wi-Fi notification", .decline, SuperDropNotificationCategory.wifi),
            ]
            for (index, item) in presses.enumerated() {
                var command = Command(
                    id: "superdrop.test.notification.\(item.0)", order: 474 + index, title: item.1, run: { _ in press(item.2, category: item.3) })
                command.runWithoutWindow = { press(item.2, category: item.3) }
                app.commands.add(command)
            }
            // NB14: the sharer's nonce that opens the commitment is not the one it committed to, so the codes cannot agree (a "wrong code")
            var corrupt = Command(id: "superdrop.test.share-corrupt-nonce", order: 495, title: "Super Drop: the next Wi-Fi share shows a wrong code", run: { _ in SuperDropShareCenter.shared.corruptNextNonce() })
            corrupt.runWithoutWindow = { SuperDropShareCenter.shared.corruptNextNonce() }
            app.commands.add(corrupt)
            for (id, active) in [("superdrop.test.app-inactive", false), ("superdrop.test.app-active", true)] {
                var command = Command(
                    id: id, order: 480, title: active ? "Super Drop: the app is in front" : "Super Drop: the app is in the background",
                    run: { _ in SuperDropNotifications.shared.pretendActive(active) })
                command.runWithoutWindow = { SuperDropNotifications.shared.pretendActive(active) }
                app.commands.add(command)
            }
        }

        if AppServices.shared.environment.isE2E {
            // what a screen reader's custom action does (the driver cannot run one by name): "superdrop.test.action" reads <userData>/e2e-superdrop-action.json
            // ({"id": "<ID>", "action": "Move Left"}) and runs the same code the action runs; the names are in the state (`nodes[].actions`)
            var command = Command(
                id: "superdrop.test.action", order: 505, title: "Super Drop: run a screen reader action on a computer",
                run: { _ in SuperDropProbe.runAction() })
            command.runWithoutWindow = { SuperDropProbe.runAction() }
            app.commands.add(command)
            // the answer to Reset Arrangement's question without a sheet to click
            app.commands.add(
                Command(
                    id: "superdrop.test.reset-arrangement", order: 506, title: "Super Drop: reset the arrangement without asking",
                    run: { _ in SuperDropService.shared.resetArrangement() }))
            // NB16: the "Help pass signals on" switch without clicking Settings: `{"on": true}` in `<SE_USER_DATA>/e2e-superdrop-passon.json`, read once
            var help = Command(
                id: "superdrop.test.passon-help", order: 507, title: "Super Drop: set Help pass signals on from the file",
                run: { _ in SuperDropProbe.setPassOnHelp() })
            help.runWithoutWindow = { SuperDropProbe.setPassOnHelp() }
            app.commands.add(help)
        }

        app.testState.add(TestStateContribution(id: "superdrop") { SuperDropProbe.snapshot() })

        SuperDropService.shared.startIfUsed()
    }
}

enum SuperDropActions {
    /// Show the map: the pane that already shows it (anywhere in the window) comes forward; otherwise it opens in a NEW tab right after
    /// the current one. With no window open, in a window of its own.
    static func open(in context: WindowContext?) {
        SuperDropService.shared.start()
        guard let context, let controller = context.controller else {
            let model = WindowManager.model(at: AppServices.shared.environment.startPath, like: nil)
            model.showSuperDrop(in: model.activePane.id)
            WindowManager.openWindow(model: model, from: nil)
            return
        }
        if context.model.activePane.isSuperDrop { return WindowManager.show(controller) }
        if let shown = AppServices.shared.windows.tabs(of: controller).first(where: { $0.context.model.activePane.isSuperDrop }) {
            return WindowManager.show(shown)
        }
        let model = WindowManager.model(at: context.model.activePane.path, like: context.model.activePane)
        model.showSuperDrop(in: model.activePane.id)
        WindowManager.openTab(model: model, from: controller)
    }
}

enum SuperDropProbe {
    /// The e2e way to press a screen reader's custom action on a computer (see `superdrop.test.action`).
    @MainActor static func runAction() {
        let file = AppServices.shared.environment.userData.appendingPathComponent("e2e-superdrop-action.json")
        guard let data = try? Data(contentsOf: file), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let idText = json["id"] as? String, let action = json["action"] as? String, let id = SuperDropID.parse(idText)
        else { return }
        try? FileManager.default.removeItem(at: file)
        let offline = SuperDropService.shared.peers.first { $0.id == id }?.isOffline ?? false
        SuperDropArrange.actions(for: id, offline: offline).first { $0.title == action }?.run()
    }

    @MainActor static func moveBluetoothClock() {
        let url = AppServices.shared.environment.userData.appendingPathComponent("e2e-superdrop-clock.json")
        guard let data = try? Data(contentsOf: url), let job = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let seconds = (job["seconds"] as? NSNumber)?.doubleValue else { return }
        try? FileManager.default.removeItem(at: url)
        SuperDropBluetoothCenter.shared.moveClock(by: seconds)
    }

    @MainActor static func setPassOnHelp() {
        let url = AppServices.shared.environment.userData.appendingPathComponent("e2e-superdrop-passon.json")
        guard let data = try? Data(contentsOf: url), let job = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let on = job["on"] as? Bool else { return }
        try? FileManager.default.removeItem(at: url)
        SuperDropPassOnCenter.shared.setHelp(on)
    }

    @MainActor static func snapshot() -> [String: Any] {
        let service = SuperDropService.shared
        func person(_ id: SuperDropID, _ name: String, _ os: SuperDropOS) -> [String: Any] {
            ["id": id.string, "shortID": id.shortString, "name": name, "os": os.token]
        }
        var result: [String: Any] = [
            "peers": service.peers.map { peer -> [String: Any] in
                var item = person(peer.id, peer.hello.name, peer.hello.os)
                item["slot"] = peer.slot
                // NB10: grey, when last seen, the colour it announces, where it was put, what a screen reader is offered, the node's label
                item["offline"] = peer.isOffline
                item["via"] = peer.reachedThrough.map { $0.isEmpty ? "another computer" : $0 } ?? ""  // NB16: who passes it on ("" = not passed on)
                item["steps"] = peer.steps
                item["lastSeen"] = peer.lastSeen.map { SuperDropLastSeen.text(since: $0, now: service.clock) } ?? ""
                item["colour"] = peer.hello.colour ?? ""
                item["actions"] = SuperDropArrange.actions(for: peer.id, offline: peer.isOffline).map(\.title)
                if let place = peer.placement { item["placement"] = ["angle": place.angle, "distance": place.distance] }
                // NB13 (§20.9): on another network, where the layout puts it, how far Bluetooth says it is
                item["anotherNetwork"] = peer.anotherNetwork
                if let place = peer.layoutPlace { item["layoutPlace"] = ["angle": place.angle, "distance": place.distance] }
                item["distance"] = SuperDropBluetoothCenter.shared.distanceWords(of: peer.id) ?? ""
                // NB8 (§15.1): the road the map shows, and every road the computer was seen on, best first
                item["road"] = service.shownRoad(of: peer.id)?.token ?? ""
                item["fromHelper"] = service.fromHelper.contains(peer.id)  // NB15: drawn from the login helper's cache, no live endpoint yet
                item["hasEndpoint"] = service.endpoint(of: peer.id) != nil
                item["roadWord"] = service.shownRoad(of: peer.id)?.word ?? ""
                item["roads"] = service.orderedRoads(of: peer.id).map(\.kind.token)
                return item
            },
            "advertising": service.advertising, "browsing": service.browsing, "started": service.started,
            "transport": service.transportName, "keyStore": service.keyStoreName, "identityCreated": service.identityCreated,
            "changes": service.changes, "problem": service.problem ?? NSNull(),
            "selected": service.selected?.string ?? NSNull(),
        ]
        for (key, value) in SuperDropExchanges.shared.testState { result[key] = value }
        result["background"] = SuperDropBackground.shared.testState
        result["ready"] = SuperDropReadyInBackground.shared.testState.merging([
            "fromHelper": service.fromHelper.map(\.string).sorted(), "cacheDrawn": service.cacheDrawn, "cacheConfirmed": service.cacheConfirmed,
            "discoveryHeld": service.discoveryHeldNow,
        ]) { $1 }
        result["visibility"] = SuperDropVisibilityCenter.shared.testState.merging([
            "hiddenByMode": service.hiddenByMode, "republished": service.visibilityRepublished,
        ]) { $1 }
        result["receiveFolder"] = SuperDropReceiveCenter.shared.testState
        result["passOn"] = SuperDropPassOnCenter.shared.testState  // NB16: counts only for what this Mac passes on for others; the far computers it reaches and how

        result["bluetooth"] = SuperDropBluetoothCenter.shared.testState
        result["shareWifi"] = SuperDropShareCenter.shared.testState
        result["mapRing"] = SuperDropMapProbe.ring
        result["endpoints"] = service.endpointTexts
        result["declaredRoads"] = service.declaredRoadTokens
        result["pid"] = Int(ProcessInfo.processInfo.processIdentifier)
        result["tls"] =
            [
                "listening": service.linePort != nil, "port": service.linePort.map { Int($0) } ?? 0,
                "handshakes": SuperDropExchanges.shared.handshakes, "refused": SuperDropExchanges.shared.refusedState,
            ] as [String: Any]
        result["me"] = service.me.map { person($0.id, $0.name, $0.os) } ?? NSNull()
        // NB12 (§19): the checklist, the typed computers, the computers that need an update, my own address
        let why = SuperDropWhyModel.shared
        let connect = SuperDropConnect.shared
        result["why"] =
            [
                "open": why.isOpen, "recomputes": why.recomputes, "firewallReads": why.firewallReads, "settingsOpened": why.settingsOpened,
                "checks": why.checks.map { check -> [String: Any] in
                    ["id": check.id.rawValue, "status": check.status.rawValue, "sentence": check.sentence, "details": check.details, "fix": check.fix?.rawValue ?? ""]
                },
                "firstProblem": why.firstProblem?.id.rawValue ?? "",
            ] as [String: Any]
        result["address"] = service.myAddressText ?? ""
        result["defaultPort"] = SuperDropTypedAddress.defaultPort
        result["connect"] =
            [
                "asks": connect.asks, "lastAddress": connect.lastAddress ?? "", "lastResult": connect.lastResult ?? "", "lastError": connect.lastError ?? "",
                "sheetShown": connect.sheetShown, "connecting": connect.connecting ?? "", "log": service.connectLog, "retries": service.typedRetries, "retriesSkipped": service.typedRetriesSkipped,
            ] as [String: Any]
        result["typed"] = service.typedBook.entries.map { ["id": $0.id.string, "name": $0.name, "address": $0.address, "live": service.typedLive[$0.id] != nil, "networks": $0.networks.count] as [String: Any] }
        result["addedByAddress"] = service.addedByAddress.map(\.string).sorted()
        result["incompatible"] = service.peers.compactMap { peer -> [String: Any]? in
            guard let compat = service.incompatibility(of: peer.id) else { return nil }
            return ["id": peer.id.string, "subtitle": compat.subtitle, "reason": compat.reason(name: peer.hello.name), "appVersion": compat.appVersion ?? ""]
        }
        result["versions"] = ["supported": SuperDropVersions.supported, "appVersion": SuperDropVersions.appVersion]
        // NB10 (§17): placements, the grey computers, my name and colour, the list, what a screen reader is offered
        let profile = SuperDropProfileCenter.shared
        result["arrange"] =
            [
                "placed": service.peers.compactMap { peer -> [String: Any]? in
                    guard let place = peer.placement else { return nil }
                    return ["id": peer.id.string, "angle": place.angle, "distance": place.distance]
                },
                "points": SuperDropMapProbe.points, "shrink": SuperDropMapProbe.shrink,
                "saved": service.placementsSaved, "resets": service.arrangementResets, "resetAsks": SuperDropArrange.resetAsks,
                "hasHandPlaced": service.hasHandPlaced,
                "offline": service.peers.filter(\.isOffline).map { peer -> [String: Any] in
                    ["id": peer.id.string, "name": peer.hello.name, "lastSeen": SuperDropLastSeen.text(since: peer.lastSeen ?? service.clock, now: service.clock)]
                },
                "colours": Dictionary(uniqueKeysWithValues: service.peers.map { ($0.id.string, $0.hello.colour ?? "") }),
                "stepNames": SuperDropArrange.Step.allCases.map(\.title),
            ] as [String: Any]
        result["profile"] =
            [
                "name": profile.profile.name ?? "", "colour": profile.profile.colour ?? "", "changes": profile.changes,
                "republished": service.profileRepublished, "announcedName": service.me?.name ?? "", "announcedColour": service.me?.colour ?? "",
            ] as [String: Any]
        result["list"] = SuperDropListRow.rows(from: service).map { row -> [String: Any] in
            [
                "id": row.id.string, "name": row.name, "system": row.system, "shortID": row.shortID, "road": row.road, "status": row.status,
                "trusted": row.trusted, "blocked": row.blocked, "offline": row.offline, "colour": row.colour ?? "", "warning": row.warning ?? "",
            ]
        }
        result["viewMode"] = SuperDropViewChoice.shared.showsList ? "list" : "map"
        return result
    }
}
