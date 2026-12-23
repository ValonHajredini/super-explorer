import AppKit
import Observation
import SuperExplorerCore
import SwiftUI

/// NB10 (rule book §17): what the person does to the arrangement of the map — a step by keyboard or VoiceOver, Reset Arrangement — and the
/// choice between the map and the list. The same code runs from the node's menu, the commands (File / View menu lines) and the screen reader's actions.
@MainActor
enum SuperDropArrange {
    enum Step: CaseIterable {
        case left, right, up, down, closer, farther

        /// "Move Left" …, the words of the screen reader's custom action and of the menu line.
        var title: String {
            switch self {
            case .left: String(localized: "Move Left")
            case .right: String(localized: "Move Right")
            case .up: String(localized: "Move Up")
            case .down: String(localized: "Move Down")
            case .closer: String(localized: "Move Closer")
            case .farther: String(localized: "Move Farther")
            }
        }
    }

    /// One step of the keyboard (⌥⇧ + an arrow), or of a VoiceOver action. The place is saved as any hand placement is.
    @discardableResult
    static func move(_ id: SuperDropID, _ step: Step) -> Bool {
        let service = SuperDropService.shared
        guard let peer = service.peers.first(where: { $0.id == id }) else { return false }
        let shrink = SuperDropMapProbe.shrink
        let geometry = SuperDropArrangement(shrink: shrink)
        let others = service.otherPoints(excluding: id, geometry: geometry)
        let here = peer.shownPlace ?? geometry.placement(at: geometry.point(ofSlot: peer.slot))
        let wanted: SuperDropPlacement
        switch step {
        case .left: wanted = geometry.moved(here, dx: -1, dy: 0, others: others)
        case .right: wanted = geometry.moved(here, dx: 1, dy: 0, others: others)
        case .up: wanted = geometry.moved(here, dx: 0, dy: -1, others: others)
        case .down: wanted = geometry.moved(here, dx: 0, dy: 1, others: others)
        case .closer: wanted = geometry.steppedAlongRay(here, closer: true, others: others)
        case .farther: wanted = geometry.steppedAlongRay(here, closer: false, others: others)
        }
        service.select(id)
        return service.place(id, wanted: wanted, shrink: shrink) != nil
    }

    /// Reset Arrangement… asks first (the sheet is the system's, as every question of the app); only "Reset Arrangement" changes anything.
    /// What a screen reader offers on a computer's node (§17.4): the same things as its menu, and the steps that stand for the drag.
    /// One list for the node, and for the e2e command that runs an action by its name.
    static func actions(for id: SuperDropID, offline: Bool) -> [(title: String, run: @MainActor () -> Void)] {
        let trust = SuperDropTrust.shared
        var list: [(title: String, run: @MainActor () -> Void)] = []
        if !offline, SuperDropService.shared.incompatibility(of: id) == nil { list.append((String(localized: "Send Files…"), { SuperDropSend.choose(for: id) })) }
        if SuperDropShareCenter.shared.canShare(to: id) { list.append((String(localized: "Share Wi-Fi…"), { SuperDropShareCenter.shared.beginShare(to: id) })) }
        if SuperDropService.shared.isTyped(id) { list.append((String(localized: "Forget Address"), { SuperDropService.shared.forgetTyped(id) })) }
        if trust.isBlocked(id) {
            list.append((String(localized: "Unblock"), { trust.unblock(id) }))
        } else {
            if trust.isTrusted(id) {
                list.append((String(localized: "Stop Trusting"), { trust.stopTrusting(id) }))
            } else {
                list.append((String(localized: "Trust…"), { trust.startTrusting(id) }))
            }
            list.append((String(localized: "Block"), { trust.blockComputer(id) }))
        }
        for step in [Step.left, .right, .closer, .farther] { list.append((step.title, { move(id, step) })) }
        return list
    }

    static func askReset(on window: NSWindow? = nil) {
        let service = SuperDropService.shared
        guard service.hasHandPlaced else { return }
        resetAsks += 1
        let target = window ?? NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.windowController is BrowserWindowController })
        PlainAlert.present(
            on: target, title: String(localized: "Reset the arrangement?"),
            detail: String(localized: "Every computer goes back to the place Super Drop gives it. Nothing else changes."),
            buttons: [String(localized: "Reset Arrangement"), String(localized: "Cancel")], style: .informational
        ) { index in
            if index == 0 { SuperDropService.shared.resetArrangement() }
        }
    }

    /// How often the question was asked (test state).
    private(set) static var resetAsks = 0

    /// The words of an offline computer's Send Files… when it cannot be used.
    /// The node says when it was last seen; this line says why it cannot be sent to (one or two lines, never cut off).
    static func offlineReason(_ name: String, lastSeen: Date, now: Date) -> String {
        String(localized: "“\(name)” is not on this network now.")
    }
}

/// The Map | List choice (rule book §17.5), remembered per person in settings namespace `superdrop-view`.
@MainActor
@Observable
final class SuperDropViewChoice {
    static let shared = SuperDropViewChoice()

    private nonisolated struct Stored: Codable, Equatable { var list = false }

    private(set) var showsList: Bool

    private init() {
        showsList = AppServices.shared.settings.get("superdrop-view", as: Stored.self, fallback: Stored()).list
    }

    func set(list: Bool) {
        guard list != showsList else { return }
        showsList = list
        try? AppServices.shared.settings.set("superdrop-view", Stored(list: list))
    }
}

/// One row of the list: the same facts the map's node shows, read from the same model.
nonisolated struct SuperDropListRow: Identifiable, Equatable, Sendable {
    var id: SuperDropID
    var name: String
    var system: String
    var shortID: String
    var road: String
    var status: String
    var trusted: Bool
    var blocked: Bool
    var offline: Bool
    var colour: String?
    var warning: String?

    /// What a screen reader says for the row: the same facts as the node's label (name, system, trusted, road, status, and why a grey one cannot be sent to).
    var spokenLabel: String {
        var parts = [name, system]
        if trusted { parts.append(String(localized: "trusted")) }
        if blocked { parts.append(String(localized: "blocked")) }
        if warning != nil { parts.append(String(localized: "looks like a trusted computer")) }
        if !road.isEmpty { parts.append(String(localized: "reached over \(road)")) }
        if !status.isEmpty { parts.append(status.lowercasedFirst) }
        if offline { parts.append(String(localized: "not on this network now, so files can’t be sent to it")) }
        return parts.joined(separator: ", ")
    }

    @MainActor
    static func rows(from service: SuperDropService) -> [SuperDropListRow] {
        let trust = SuperDropTrust.shared
        let exchanges = SuperDropExchanges.shared
        return service.peers.map { peer in
            var status = ""
            if let via = peer.reachedThrough {
                status = SuperDropPassOnText.reachedThrough(via)
            } else if let seen = peer.lastSeen {
                status = SuperDropLastSeen.text(since: seen, now: service.clock)
            }
            if let outgoing = exchanges.outgoing(for: peer.id), outgoing.isActive || outgoing.state == .noContact || outgoing.state == .paused {
                status = outgoing.statusText
            } else if let held = exchanges.heldIncoming(for: peer.id), let text = held.pausedText {
                status = text
            }
            if trust.isBlocked(peer.id) { status = String(localized: "Blocked") }
            return SuperDropListRow(
                id: peer.id, name: peer.hello.name, system: SuperDropMapView.systemName(peer.hello.os), shortID: peer.id.shortString,
                road: service.shownRoad(of: peer.id)?.word ?? "", status: status, trusted: trust.isTrusted(peer.id), blocked: trust.isBlocked(peer.id),
                offline: peer.isOffline, colour: peer.hello.colour, warning: trust.lookalike(of: peer.id, name: peer.hello.name))
        }
    }
}

/// The same computers as a stock table (rule book §17.5): picture, name (with the seal or the lookalike warning), system, short ID, road, and what is going on.
struct SuperDropListView: View {
    let service: SuperDropService
    @State private var order = [KeyPathComparator(\SuperDropListRow.name, comparator: .localizedStandard)]

    var body: some View {
        let rows = SuperDropListRow.rows(from: service).sorted(using: order)
        Table(rows, selection: Binding(get: { service.selected }, set: { service.select($0) }), sortOrder: $order) {
            TableColumn(String(localized: "Name"), value: \.name) { row in
                HStack(spacing: 8) {
                    SuperDropPicture(id: row.id, colour: row.colour, grey: row.offline)
                        .frame(width: 20, height: 20)
                    Text(row.name)
                        .foregroundStyle(row.offline ? .secondary : .primary)
                        .lineLimit(1)
                    if row.trusted { SuperDropTrustedSeal() }
                    if row.warning != nil {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .accessibilityLabel(String(localized: "Looks like a trusted computer"))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.spokenLabel)
                .accessibilityIdentifier("superdrop.list.name:\(row.id.string)")
            }
            .width(min: 140, ideal: 200)
            TableColumn(String(localized: "System")) { row in
                Text(row.system).foregroundStyle(.secondary)
                    .accessibilityIdentifier("superdrop.list.system:\(row.id.string)")
            }
            .width(min: 60, ideal: 80)
            TableColumn(String(localized: "ID")) { row in
                Text(row.shortID).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("superdrop.list.id:\(row.id.string)")
            }
            .width(min: 90, ideal: 110)
            TableColumn(String(localized: "Road")) { row in
                Text(row.road).foregroundStyle(.secondary)
                    .accessibilityIdentifier("superdrop.list.road:\(row.id.string)")
            }
            .width(min: 50, ideal: 70)
            TableColumn(String(localized: "Status")) { row in
                Text(row.status).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("superdrop.list.status:\(row.id.string)")
            }
            .width(min: 120, ideal: 220)
        }
        .contextMenu(forSelectionType: SuperDropID.self) { ids in
            if let id = ids.first, let peer = service.peers.first(where: { $0.id == id }) {
                SuperDropNodeMenu(peer: peer, service: service)
            }
        }
        .onKeyPress(.return) {
            // Return = Send Files…, as on the map (a grey computer cannot be sent to)
            guard let id = service.selected, service.peers.first(where: { $0.id == id })?.isOffline == false else { return .ignored }
            SuperDropSend.choose(for: id)
            return .handled
        }
        .accessibilityIdentifier("superdrop.list")
        .accessibilityLabel(String(localized: "Super Drop computers"))
        .overlay {
            if rows.isEmpty {
                Text(String(localized: "Looking for computers…")).font(.title3).foregroundStyle(.secondary)
                    .accessibilityIdentifier("superdrop.list.empty")
            }
        }
    }
}

/// The lines of a computer's right-click menu: Send Files…, then the trust lines. Shared by the map's nodes and the list's rows.
struct SuperDropNodeMenu: View {
    let peer: SuperDropPeer
    let service: SuperDropService

    var body: some View {
        Button(String(localized: "Send Files…")) { SuperDropSend.choose(for: peer.id) }
            .disabled(peer.isOffline || service.incompatibility(of: peer.id) != nil)
        if SuperDropShareCenter.shared.canShare(to: peer.id) {
            Button(String(localized: "Share Wi-Fi…")) { SuperDropShareCenter.shared.beginShare(to: peer.id) }
        }
        Divider()
        let trust = SuperDropTrust.shared
        if trust.isBlocked(peer.id) {
            Button(String(localized: "Unblock")) { trust.unblock(peer.id) }
        } else {
            if trust.isTrusted(peer.id) {
                Button(String(localized: "Stop Trusting")) { trust.stopTrusting(peer.id) }
                Toggle(String(localized: "Accept without asking"), isOn: Binding(get: { trust.book.trustedEntry(peer.id)?.acceptWithoutAsking == true }, set: { trust.setAcceptWithoutAsking(peer.id, $0) }))
            } else {
                Button(String(localized: "Trust…")) { trust.startTrusting(peer.id) }
            }
            Button(String(localized: "Block")) { trust.blockComputer(peer.id) }
        }
        if service.isTyped(peer.id) {
            Divider()
            Button(String(localized: "Forget Address")) { service.forgetTyped(peer.id) }
        }
    }
}

/// This Mac's own menu on the map (§17.6): who can see it (NB9), its colour, and where its name is typed.
struct SuperDropMeMenu: View {
    var body: some View {
        let visibility = SuperDropVisibilityCenter.shared
        ForEach(SuperDropVisibility.allCases, id: \.self) { mode in
            Toggle(mode.choiceText, isOn: Binding(get: { visibility.mode == mode && !visibility.isNew }, set: { _ in visibility.choose(mode) }))
        }
        Divider()
        let profile = SuperDropProfileCenter.shared
        Menu(String(localized: "Colour")) {
            Toggle(SuperDropColourText.title(nil), isOn: Binding(get: { profile.profile.colour == nil }, set: { _ in profile.setColour(nil) }))
            Divider()
            ForEach(SuperDropIdenticon.hueNames, id: \.self) { name in
                Toggle(SuperDropColourText.title(name), isOn: Binding(get: { profile.profile.colour == name }, set: { _ in profile.setColour(name) }))
            }
        }
        Button(String(localized: "Name…")) { SettingsWindowController.shared.show(paneID: SuperDropBackground.paneID) }
        Divider()
        Button(String(localized: "Connect to Computer by Address…")) { SuperDropConnect.begin() }
    }
}
