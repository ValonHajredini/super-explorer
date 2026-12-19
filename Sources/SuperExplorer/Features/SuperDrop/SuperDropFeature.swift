import AppKit
import SuperExplorerCore
import SwiftUI

/// Super Drop (NB1): the other computers on your network, on a map with yours in the middle. The rules — the hello, the ID, the pictures,
/// the places — are the rule book's (`docs/superdrop/RULEBOOK.md`) and Core's `SuperDrop/`; this is the Mac's side of them.
final class SuperDropFeature: Feature {
    /// The tab's, the row's and the path bar's symbol.
    static let symbol = "dot.radiowaves.left.and.right"

    override class func register(in app: AppRegistry) {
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

        // File ▸ Send File with Super Drop… — enabled while a computer on the map is picked (the map's own button does the same)
        app.commands.add(
            Command(
                id: "superdrop.send-file", order: 471, title: String(localized: "Send File with Super Drop…"), menu: .file(46, order: 1),
                symbol: symbol, when: { _ in SuperDropService.shared.selected != nil },
                run: { _ in if let id = SuperDropService.shared.selected { SuperDropSend.choose(for: id) } }))

        // the two answers a test gives to the question that was asked last (a real click on the card does the same)
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(
                    id: "superdrop.test.accept", order: 472, title: "Accept the Super Drop question",
                    when: { _ in !SuperDropExchanges.shared.asking.isEmpty }, run: { _ in SuperDropExchanges.shared.asking.last?.accept() }))
            app.commands.add(
                Command(
                    id: "superdrop.test.decline", order: 473, title: "Decline the Super Drop question",
                    when: { _ in !SuperDropExchanges.shared.asking.isEmpty }, run: { _ in SuperDropExchanges.shared.asking.last?.decline() }))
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
    @MainActor static func snapshot() -> [String: Any] {
        let service = SuperDropService.shared
        func person(_ id: SuperDropID, _ name: String, _ os: SuperDropOS) -> [String: Any] {
            ["id": id.string, "shortID": id.shortString, "name": name, "os": os.token]
        }
        var result: [String: Any] = [
            "peers": service.peers.map { peer -> [String: Any] in
                var item = person(peer.id, peer.hello.name, peer.hello.os)
                item["slot"] = peer.slot
                return item
            },
            "advertising": service.advertising, "browsing": service.browsing, "started": service.started,
            "transport": service.transportName, "keyStore": service.keyStoreName, "identityCreated": service.identityCreated,
            "changes": service.changes, "problem": service.problem ?? NSNull(),
            "selected": service.selected?.string ?? NSNull(),
        ]
        for (key, value) in SuperDropExchanges.shared.testState { result[key] = value }
        result["endpoints"] = service.endpointTexts
        result["pid"] = Int(ProcessInfo.processInfo.processIdentifier)
        result["tls"] =
            [
                "listening": service.linePort != nil, "port": service.linePort.map { Int($0) } ?? 0,
                "handshakes": SuperDropExchanges.shared.handshakes, "refused": SuperDropExchanges.shared.refusedState,
            ] as [String: Any]
        result["me"] = service.me.map { person($0.id, $0.name, $0.os) } ?? NSNull()
        return result
    }
}
