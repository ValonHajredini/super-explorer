import AppKit
import SuperExplorerCore
import SwiftUI
import UniformTypeIdentifiers

/// The Super Drop pane: this computer in the middle, the others around it (NB1).
final class SuperDropMapViewController: NSViewController, FocusableContent {
    private let context: PaneContext
    private var host: NSHostingView<SuperDropMapView>?

    init(context: PaneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    var focusTarget: NSView { host ?? view }

    override func loadView() {
        // the pane's own material, like the unreadable-folder state: the content background the system draws under a list
        let root = NSVisualEffectView()
        root.material = .contentBackground
        root.blendingMode = .withinWindow
        root.state = .followsWindowActiveState
        let hosting = NSHostingView(rootView: SuperDropMapView(service: .shared))
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.setAccessibilityIdentifier("superdrop.map")
        root.addSubview(hosting)
        let safe = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            hosting.topAnchor.constraint(equalTo: safe.topAnchor),
            hosting.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            hosting.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
        ])
        host = hosting
        view = root
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if !countedAsVisible {
            countedAsVisible = true
            SuperDropBluetoothCenter.shared.mapAppeared()
        }
        if context.isActivePane, let host, view.window?.firstResponder == nil || view.window?.firstResponder === view.window {
            view.window?.makeFirstResponder(host)
        }
    }

    private var countedAsVisible = false

    isolated deinit {
        if countedAsVisible { SuperDropBluetoothCenter.shared.mapDisappeared() }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if countedAsVisible {
            countedAsVisible = false
            SuperDropBluetoothCenter.shared.mapDisappeared()
        }
    }
}

// MARK: the map

struct SuperDropMapView: View {
    let service: SuperDropService
    let exchanges = SuperDropExchanges.shared

    private let nodeSize: CGFloat = 76
    private let meSize: CGFloat = 96
    /// A node is its disc and, under it, two lines of words in a block this wide; the block is what the rings give way to.
    private static let blockWidth: CGFloat = 150
    private static let labelHeight: CGFloat = 6 + 17 + 15

    /// What a map needs to read well, however many rings it has. **A pane smaller than this scrolls** (the map is never squeezed: a node
    /// stays a node and its words stay readable; the pane opens centred on me). SP1's smallest pane (240 × 160) therefore shows the middle
    /// of the map and a scroll bar, a default window shows all of it.
    private struct Plan {
        let canvas: CGSize
        let center: CGPoint
        let rings: Int
        let first: CGSize
        let shrink: CGFloat

        static let stepX: CGFloat = 140
        static let stepY: CGFloat = 130
        /// The first ring's own radii (the ring's shape, 160 : 140): they are never bigger than this, and `shrink` makes both smaller by the
        /// same factor, so the ring only gets smaller, never squashed. A node and its words stay the system's size.
        static let baseX: CGFloat = 160
        static let baseY: CGFloat = 140
        /// The least `shrink`: under it two computers' blocks would touch (a block is up to 150 pt wide) or a computer straight above would meet
        /// this one's words.
        static let leastShrink: CGFloat = 0.88
        /// Room a computer's block needs outside the outermost ring. Beside the ring (nobody straight above or below) the ring itself is the
        /// highest and lowest thing drawn; with a computer at the top or bottom of a ring its disc sticks out above it and its words below it.
        static let sideMargin: CGFloat = 80
        static func margins(verticalNeighbour: Bool) -> (top: CGFloat, bottom: CGFloat) { verticalNeighbour ? (48, 84) : (12, 12) }

        /// How much of the ring's own size fits in `room` (1 = all of it, never more; never under `leastShrink`).
        static func shrink(rings: Int, room: CGSize, verticalNeighbour: Bool) -> CGFloat {
            let span = CGFloat(max(rings, 1) - 1)
            let m = margins(verticalNeighbour: verticalNeighbour)
            let fitHeight = ((room.height - m.top - m.bottom) / 2 - stepY * span) / baseY
            let fitWidth = (room.width / 2 - sideMargin - stepX * span) / baseX
            return max(leastShrink, min(1, fitHeight, fitWidth))
        }

        /// The least room `rings` rings need at that `shrink`. **A pane with less scrolls.**
        static func need(rings: Int, shrink: CGFloat, verticalNeighbour: Bool) -> CGSize {
            let span = CGFloat(max(rings, 1) - 1)
            let m = margins(verticalNeighbour: verticalNeighbour)
            return CGSize(
                width: 2 * (baseX * shrink + stepX * span + sideMargin),
                height: 2 * (baseY * shrink + stepY * span) + m.top + m.bottom)
        }

        /// `canvas` is the size the map is drawn at (never under `need`); everything drawn is centred in it.
        init(canvas: CGSize, rings: Int, hasPeers: Bool, shrink: CGFloat, verticalNeighbour: Bool) {
            self.rings = rings
            self.canvas = canvas
            let m = Self.margins(verticalNeighbour: verticalNeighbour)
            let lean = (m.top - m.bottom) / 2
            center = CGPoint(x: canvas.width / 2, y: canvas.height / 2 + lean - (hasPeers ? 0 : 6))
            first = CGSize(width: Self.baseX * shrink, height: Self.baseY * shrink)
            self.shrink = shrink
        }

        func radii(ring: Int) -> CGSize {
            CGSize(width: first.width + Self.stepX * CGFloat(ring), height: first.height + Self.stepY * CGFloat(ring))
        }

        /// Where a computer is drawn (its disc's centre): the place the person gave it (NB10, §17.1), else its automatic slot (§5).
        func point(of peer: SuperDropPeer) -> CGPoint {
            guard let placement = peer.shownPlace else { return point(slot: peer.slot) }
            let p = SuperDropArrangement(shrink: Double(shrink)).point(of: placement)
            return CGPoint(x: center.x + CGFloat(p.x), y: center.y + CGFloat(p.y))
        }

        func point(slot: Int) -> CGPoint {
            let position = SuperDropMapSlots.position(of: slot)
            let r = radii(ring: position.ring)
            let turn = SuperDropMapSlots.angle(of: slot) * 2 * .pi
            return CGPoint(x: center.x + CGFloat(sin(turn)) * r.width, y: center.y - CGFloat(cos(turn)) * r.height)
        }
    }

    /// A computer straight above or below this one on its ring: its block sticks out above / below the ring.
    private var hasVerticalNeighbour: Bool {
        service.peers.contains { abs(cos((($0.shownPlace?.angle) ?? SuperDropMapSlots.angle(of: $0.slot)) * 2 * .pi)) > 0.9 }
    }

    private var ringCount: Int {
        max(1, service.peers.map { $0.shownPlace.map { max(1, Int($0.distance.rounded(.up))) } ?? SuperDropMapSlots.position(of: $0.slot).ring + 1 }.max() ?? 1)
    }

    /// The disc being dragged right now (its centre in the map's own points), or nil.
    private struct Dragging: Equatable {
        var id: SuperDropID
        var point: CGPoint
    }
    @State private var dragging: Dragging?

    var body: some View {
        // a question card is a bar under the map, never over it: the map's area ends above the card and the map centres in what is left
        VStack(spacing: 0) {
            viewSwitch
            SuperDropChooseStrip()
            Group {
                if SuperDropHistoryPage.shared.isShown {
                    SuperDropHistoryView()
                } else if SuperDropViewChoice.shared.showsList {
                    SuperDropListView(service: service)
                } else {
                    mapArea
                }
            }
            .opacity(SuperDropWhyModel.shared.isOpen ? 0.15 : 1)
            // NB12 (§19.1): the checks sit ON the map, over the top of it, never in a window of their own
            .overlay(alignment: .top) {
                if SuperDropWhyModel.shared.isOpen {
                    // the card never grows past the room the map has: at the smallest map its rows scroll (§19.1)
                    GeometryReader { geometry in
                        SuperDropWhyPanel(why: SuperDropWhyModel.shared, maxHeight: geometry.size.height)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                }
            }
            SuperDropWhyLine(why: SuperDropWhyModel.shared)
            // NB7: a computer that wants to trust this one asks with a small card of its own (§14.6)
            ForEach(SuperDropTrust.shared.requests) { request in
                SuperDropPairingRequestCard(model: request, style: .map)
                    .padding(.vertical, 16)
                    .transition(.opacity)
            }
            // NB14 (§21.6): a Wi-Fi share, from either side, until the person has read how it ended
            ForEach(SuperDropShareCenter.shared.cards) { session in
                SuperDropShareCard(session: session, style: .map)
                    .padding(.vertical, 16)
                    .transition(.opacity)
            }
            if let question = exchanges.asking.first {
                SuperDropQuestionCard(question: question, style: .map)
                    .padding(.vertical, 16)
                    .transition(.opacity)
            }
            SuperDropBluetoothLines(bluetooth: SuperDropBluetoothCenter.shared)
            SuperDropNetworkLine(visibility: SuperDropVisibilityCenter.shared)
            SuperDropReceiveFolderLine(receive: SuperDropReceiveCenter.shared)
            SuperDropNotificationsLine(notifications: SuperDropNotifications.shared)
            SuperDropReadyOffer(background: SuperDropBackground.shared, notifications: SuperDropNotifications.shared)
            SuperDropBackgroundLine(background: SuperDropBackground.shared, notifications: SuperDropNotifications.shared)
        }
        .animation(.default, value: exchanges.asking.first?.transferID)
    }

    /// Map | List (NB10, §17.5): a stock segmented control above the computers; the choice is remembered.
    private var viewSwitch: some View {
        let choice = SuperDropViewChoice.shared
        let history = SuperDropHistoryPage.shared
        // Map | List | History (NB11, §18.4): the first two are the remembered choice, History is a look at the past (not remembered)
        let page = Binding<Int>(
            get: { history.isShown ? 2 : (choice.showsList ? 1 : 0) },
            set: { value in
                history.isShown = value == 2
                if value != 2 { choice.set(list: value == 1) } else { SuperDropHistory.shared.refresh() }
            })
        return Picker(String(localized: "Show computers as"), selection: page) {
            Text(String(localized: "Map")).tag(0)
            Text(String(localized: "List")).tag(1)
            Text(String(localized: "History")).tag(2)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .accessibilityIdentifier("superdrop.view-switch")
    }

    private var mapArea: some View {
        GeometryReader { room in
            let vertical = hasVerticalNeighbour
            let shrink = Plan.shrink(rings: ringCount, room: room.size, verticalNeighbour: vertical)
            let need = held(Plan.need(rings: ringCount, shrink: shrink, verticalNeighbour: vertical), shrink: shrink, verticalNeighbour: vertical)
            let canvas = CGSize(width: max(need.width, room.size.width), height: max(need.height, room.size.height))
            ScrollView([.horizontal, .vertical]) {
                // the map is as big as the room above the question card (and beside the sidebar) and grows past it only when that is less
                // than `need`: then the pane scrolls and the ring is never under the card
                map(Plan(canvas: canvas, rings: ringCount, hasPeers: !service.peers.isEmpty, shrink: shrink, verticalNeighbour: vertical))
                    .frame(width: canvas.width, height: canvas.height)
            }
            .defaultScrollAnchor(.center)
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .upArrow, .rightArrow, .downArrow]) { press in arrow(press) }
        .onKeyPress(.return) {
            guard let id = service.selected, service.peers.first(where: { $0.id == id })?.isOffline == false else { return .ignored }
            // NB11: in the choose mode Return sends what was picked to the selected computer
            if SuperDropChooseMode.shared.isActive { SuperDropChooseMode.shared.choose(id); return .handled }
            SuperDropSend.choose(for: id)
            return .handled
        }
        .onKeyPress(.escape) {
            if SuperDropChooseMode.shared.isActive { SuperDropChooseMode.shared.cancel(); return .handled }
            service.select(nil)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Super Drop map"))
        .animation(.default, value: service.peers.map(\.id))
    }

    /// `need`, made big enough to hold every computer's words **and what hangs under the picked one** (its button, the reason a grey computer cannot be sent
    /// to, the answer to a file): a computer dropped low on the map must not have those cut off at the canvas's edge (NB10 review). The pane scrolls instead.
    private func held(_ need: CGSize, shrink: CGFloat, verticalNeighbour: Bool) -> CGSize {
        let geometry = SuperDropArrangement(shrink: Double(shrink))
        let margins = Plan.margins(verticalNeighbour: verticalNeighbour)
        let lean = (margins.top - margins.bottom) / 2
        let pad: CGFloat = 12
        var result = need
        for peer in service.peers {
            let p = peer.shownPlace.map { geometry.point(of: $0) } ?? geometry.point(ofSlot: peer.slot)
            let actions = actionsHeight(for: peer)
            let width = actions > 0 ? max(Self.blockWidth, Self.actionsWidth) : Self.blockWidth
            let bottom = CGFloat(p.y) + nodeSize / 2 + Self.labelHeight + 6 + (actions > 0 ? Self.actionsGap + actions : 0)
            let top = -CGFloat(p.y) + nodeSize / 2 + 3
            result.width = max(result.width, 2 * (abs(CGFloat(p.x)) + width / 2 + pad))
            result.height = max(result.height, 2 * (bottom + pad + lean), 2 * (top + pad - lean))
        }
        return result
    }

    private func map(_ plan: Plan) -> some View {
        // where each node's block (disc + words) is, so the ring strokes can stop short of it
        func block(at disc: CGPoint, diameter: CGFloat, actions: CGFloat = 0, extra: CGFloat = 0) -> CGRect {
            let width = actions > 0 ? max(Self.blockWidth, Self.actionsWidth) : Self.blockWidth
            let height = diameter + Self.labelHeight + extra + (actions > 0 ? Self.actionsGap + actions : 0)
            return CGRect(x: disc.x - width / 2, y: disc.y - diameter / 2, width: width, height: height)
        }
        // a computer being dragged is drawn under the pointer; every other one where it is (placed by hand, or at its slot)
        func disc(_ peer: SuperDropPeer) -> CGPoint {
            if let dragging, dragging.id == peer.id { return dragging.point }
            return plan.point(of: peer)
        }
        SuperDropMapProbe.shrink = Double(plan.shrink)
        SuperDropMapProbe.points = Dictionary(
            uniqueKeysWithValues: service.peers.map { ($0.id.string, [Double(disc($0).x - plan.center.x), Double(disc($0).y - plan.center.y)]) })
        var blocks: [CGRect] = []
        if service.me != nil { blocks.append(block(at: plan.center, diameter: meSize, extra: Self.stateHeight * 2)) }
        // the words and the button under a computer are part of its block: no ring stroke runs through them either
        for peer in service.peers {
            blocks.append(block(at: disc(peer), diameter: nodeSize, actions: actionsHeight(for: peer)))
        }
        return ZStack {
            // the empty map: its menu offers Reset Arrangement (NB10, §17.3), dimmed while nothing is placed by hand
            Color.clear
                .contentShape(Rectangle())
                .contextMenu {
                    Button(String(localized: "Reset Arrangement…")) { SuperDropArrange.askReset() }
                        .disabled(!service.hasHandPlaced)
                    Button(String(localized: "Connect to Computer by Address…")) { SuperDropConnect.begin() }
                }
                .accessibilityHidden(true)
            rings(plan: plan, avoiding: blocks)
            if let me = service.me {
                node(
                    id: me.id, name: me.name, system: String(localized: "This Mac"), subtitle: String(localized: "This Mac") + " · " + me.id.shortString,
                    diameter: meSize, isMe: true, colour: SuperDropProfileCenter.shared.profile.colour
                )
                .position(Self.blockCenter(disc: plan.center, diameter: meSize))
                ownLines(below: plan.center, diameter: meSize)
                ForEach(service.peers) { peer in
                    node(
                        id: peer.id, name: peer.hello.name, system: Self.systemName(peer.hello.os),
                        subtitle: peerSubtitle(peer), diameter: nodeSize, isMe: false,
                        road: service.shownRoad(of: peer.id), colour: peer.hello.colour, lastSeen: peer.reachedThrough == nil ? peer.lastSeen : nil, anotherNetwork: peer.anotherNetwork,
                        through: peer.reachedThrough
                    )
                    .simultaneousGesture(dragGesture(for: peer, plan: plan))
                    .position(Self.blockCenter(disc: disc(peer), diameter: nodeSize))
                }
                // under each computer: what became of the file sent to it, and the button that sends one
                ForEach(service.peers) { peer in
                    let height = actionsHeight(for: peer)
                    if height > 0 {
                        actions(for: peer)
                            .position(x: disc(peer).x, y: disc(peer).y + nodeSize / 2 + Self.labelHeight + Self.actionsGap + height / 2)
                    }
                }
            }
            if service.peers.isEmpty {
                emptyState.position(x: plan.canvas.width / 2, y: plan.center.y + meSize / 2 + Self.labelHeight + 70)
            }
        }
    }

    /// The line under a computer's name: its system and short ID; "Needs an update" / "Newer version" (§19.6); "Added by address" (§19.4).
    private func peerSubtitle(_ peer: SuperDropPeer) -> String {
        if let compat = service.incompatibility(of: peer.id) { return compat.subtitle }
        if service.addedByAddress.contains(peer.id) { return String(localized: "Added by address") }
        return Self.systemName(peer.hello.os) + " · " + peer.id.shortString
    }

    /// The words under a computer's node (the answer to the file sent to it) and, for the one picked, **Send File…** or Cancel.
    @ViewBuilder private func actions(for peer: SuperDropPeer) -> some View {
        let outgoing = exchanges.outgoing(for: peer.id)
        let selected = service.selected == peer.id
        let trust = trustParts(for: peer)
        let compat = service.incompatibility(of: peer.id)
        VStack(spacing: 4) {
            if trust.blocked {
                Text(String(localized: "Blocked"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("superdrop.blocked:\(peer.id.string)")
            }
            if let warning = trust.lookalike {
                Text(SuperDropTrustText.lookalikeWarning(trustedName: warning))
                    .font(.subheadline)
                    .foregroundStyle(Color.orange)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.lookalike:\(peer.id.string)")
            }
            if let code = trust.code, let pairing = trust.pairing {
                Text(pairing.incoming ? SuperDropTrustText.codeLine(code: code, computer: peer.hello.name) : SuperDropTrustText.askThemLine(code: code))
                    .font(.subheadline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.pair-code:\(peer.id.string)")
                HStack {
                    Button(String(localized: "They don’t match")) { pairing.press(false) }
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityIdentifier("superdrop.pair-no-match:\(peer.id.string)")
                    Button(String(localized: "They match")) { pairing.press(true) }
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityIdentifier("superdrop.pair-match:\(peer.id.string)")
                }
                .controlSize(.small)
            }
            if trust.waiting {
                Text(SuperDropTrustText.waitingForThem(computer: peer.hello.name))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("superdrop.pair-waiting:\(peer.id.string)")
            }
            if let note = trust.note, let pairing = trust.pairing {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.pair-note:\(peer.id.string)")
                    .frame(height: Self.noteHeight)
                Button(String(localized: "OK")) { pairing.dismiss() }
                    .controlSize(.small)
                    .accessibilityIdentifier("superdrop.pair-ok:\(peer.id.string)")
            }
            if let outgoing {
                Text(outgoing.statusText)
                    .font(.subheadline)
                    .foregroundStyle(outgoing.state == .failed ? Color.red : outgoing.state == .sent ? Color.green : Color.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.status:\(peer.id.string)")
                if outgoing.state != .preparing, outgoing.state != .queued, let links = SuperDropOfferText.links(count: outgoing.links) {
                    Text(links)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("superdrop.links:\(peer.id.string)")
                }
                if outgoing.state == .sent, let names = outgoing.names {
                    SuperDropNamesLine(report: names, computer: outgoing.to.name, future: false, identifier: "superdrop.names:\(peer.id.string)")
                        .frame(height: Self.namesHeight, alignment: .top)
                }
            }
            if let held = exchanges.heldIncoming(for: peer.id), let text = held.pausedText {
                // NB6: a transfer this Mac is receiving waits for its sender (the same words as its row)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.incoming-status:\(peer.id.string)")
                HStack {
                    if held.state == .noContact {
                        Button(String(localized: "Try again")) { exchanges.tryAgain(held) }
                            .accessibilityIdentifier("superdrop.try-again:\(peer.id.string)")
                    }
                    Button(held.state == .noContact ? String(localized: "Remove") : String(localized: "Cancel")) { exchanges.cancel(held) }
                        .accessibilityIdentifier("superdrop.cancel-incoming:\(peer.id.string)")
                }
                .controlSize(.small)
            }
            if let outgoing, outgoing.state == .noContact {
                HStack {
                    Button(String(localized: "Try again")) { exchanges.tryAgain(outgoing) }
                        .accessibilityIdentifier("superdrop.try-again:\(peer.id.string)")
                    Button(String(localized: "Remove")) { exchanges.cancel(outgoing) }
                        .accessibilityIdentifier("superdrop.cancel:\(peer.id.string)")
                }
                .controlSize(.small)
            } else if let outgoing, outgoing.isActive {
                Button(String(localized: "Cancel")) { exchanges.cancel(outgoing) }
                    .controlSize(.small)
                    .accessibilityIdentifier("superdrop.cancel:\(peer.id.string)")
            } else if selected {
                Button(String(localized: "Send Files…")) { SuperDropSend.choose(for: peer.id) }
                    .controlSize(.regular)
                    .disabled(peer.isOffline || compat != nil)
                    .accessibilityIdentifier("superdrop.send:\(peer.id.string)")
                if let compat {
                    // NB12 (§19.6): why it is dimmed, and the one thing that fixes it
                    Text(compat.reason(name: peer.hello.name))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 190)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("superdrop.update-reason:\(peer.id.string)")
                    // only on the Mac that is the old one: when the OTHER computer needs the update, this button would change nothing (§19.6)
                    if compat.thisNeedsUpdate {
                        Button(String(localized: "Check for Updates")) { SuperDropWhyModel.shared.perform(.checkForUpdates) }
                            .controlSize(.small)
                            .accessibilityIdentifier("superdrop.check-updates:\(peer.id.string)")
                    }
                }
                if peer.anotherNetwork {
                    Text(String(localized: "\(peer.hello.name) is on another network. Files can’t be sent until both computers are on the same network."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 190)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("superdrop.another-network:\(peer.id.string)")
                    // NB14 (§21.1): only a computer this one trusts, seen on another network
                    if SuperDropShareCenter.shared.canShare(to: peer.id) {
                        Button(String(localized: "Share Wi-Fi…")) { SuperDropShareCenter.shared.beginShare(to: peer.id) }
                            .controlSize(.small)
                            .accessibilityIdentifier("superdrop.share-wifi:\(peer.id.string)")
                    }
                } else if let seen = peer.lastSeen, peer.reachedThrough == nil {
                    // a computer that is away cannot be sent to: the reason is in words, not only a dimmed button
                    Text(SuperDropArrange.offlineReason(peer.hello.name, lastSeen: seen, now: service.clock))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("superdrop.offline-reason:\(peer.id.string)")
                }
            }
        }
        .frame(width: Self.actionsWidth, height: actionsHeight(for: peer), alignment: .top)
    }

    /// Under a node: the answer to the file sent (up to two lines) and the button. The height is fixed from what is shown, so the
    /// rings can give way to exactly this room (0 = nothing under the node).
    private static let actionsWidth: CGFloat = 230  // wide enough for "They don’t match" and "They match" side by side (NB7), never cut off
    private static let actionsGap: CGFloat = 4
    fileprivate static let statusHeight: CGFloat = 34
    fileprivate static let buttonHeight: CGFloat = 28
    /// "2 names were changed on OFFICE-PC  Show" under "Sent" (NB5).
    private static let namesHeight: CGFloat = 36
    private static let noteHeight: CGFloat = 68
    private static let blockedHeight: CGFloat = 20

    /// What the trust side of a computer shows under its node (§14): blocked, the lookalike warning, the code and the two buttons, "waiting for them", or the note of a pairing that ended badly.
    private struct TrustParts {
        var blocked = false
        var lookalike: String?
        var code: String?
        var waiting = false
        var note: String?
        var pairing: SuperDropPairingModel?

        var height: CGFloat {
            var parts: [CGFloat] = []
            if blocked { parts.append(SuperDropMapView.blockedHeight) }
            if lookalike != nil { parts.append(SuperDropMapView.statusHeight) }
            if code != nil { parts.append(SuperDropMapView.statusHeight + 4 + SuperDropMapView.buttonHeight) }
            if waiting { parts.append(SuperDropMapView.statusHeight) }
            if note != nil { parts.append(SuperDropMapView.noteHeight + 4 + SuperDropMapView.buttonHeight) }
            return parts.reduce(0, +) + CGFloat(max(0, parts.count - 1)) * 4
        }
    }

    private func trustParts(for peer: SuperDropPeer) -> TrustParts {
        let trust = SuperDropTrust.shared
        var parts = TrustParts()
        parts.blocked = trust.isBlocked(peer.id)
        parts.lookalike = trust.lookalike(of: peer.id, name: peer.hello.name)
        guard let pairing = trust.pairing(with: peer.id) else { return parts }
        // a request with no file has its own card; a question from the computer carries the code on its card while it is open
        if pairing.incoming, pairing.alone, pairing.isActive { return parts }
        let cardShowsIt = pairing.incoming && exchanges.asking.contains { $0.from.id == peer.id }
        if pairing.isActive, !cardShowsIt {
            if pairing.waitsForThem {
                parts.waiting = true
            } else if pairing.needsPress, !trust.isTrusted(peer.id) || !pairing.incoming {
                parts.code = pairing.code
            }
            parts.pairing = pairing
        } else if pairing.hasNote, pairing.outcome != .busy || !pairing.incoming {
            parts.note = pairing.message
            parts.pairing = pairing
        }
        return parts
    }

    private func actionsHeight(for peer: SuperDropPeer) -> CGFloat {
        let outgoing = exchanges.outgoing(for: peer.id)
        let hasButton = outgoing?.isActive == true || service.selected == peer.id
        let names = outgoing?.state == .sent && outgoing?.names != nil ? Self.namesHeight + 4 : 0
        let held = exchanges.heldIncoming(for: peer.id) != nil ? Self.statusHeight + Self.buttonHeight + 4 : 0
        let status = outgoing == nil ? 0 : Self.statusHeight + names
        let incompatibility = service.incompatibility(of: peer.id)
        let compatible = incompatibility == nil
        let updateButton = incompatibility?.thisNeedsUpdate == true ? Self.buttonHeight + 8 : 0
        let reason = service.selected == peer.id && peer.anotherNetwork && outgoing?.isActive != true ? Self.statusHeight * 3 + 4 + (SuperDropShareCenter.shared.canShare(to: peer.id) ? Self.buttonHeight + 4 : 0)
            : service.selected == peer.id && peer.isOffline && outgoing?.isActive != true ? Self.statusHeight + 4
            : (service.selected == peer.id && !compatible && outgoing?.isActive != true ? Self.statusHeight * 3 + 4 + updateButton : 0)
        let button = hasButton ? Self.buttonHeight + reason : 0
        let trust = trustParts(for: peer).height
        let rest = held + (held > 0 && status + button > 0 ? 4 : 0) + status + button + (status > 0 && button > 0 ? 4 : 0)
        return trust + (trust > 0 && rest > 0 ? 4 : 0) + rest
    }

    /// The node is placed by its disc's centre (that is what sits on the ring); the words hang below.
    /// NB9: the line under this computer's own node ("Visible to everyone").
    private static let stateHeight: CGFloat = 15

    private static func blockCenter(disc: CGPoint, diameter: CGFloat, extra: CGFloat = 0) -> CGPoint {
        CGPoint(x: disc.x, y: disc.y + (labelHeight + extra) / 2)
    }

    /// Test state only (`features.superdrop.mapRing`): the first ring as drawn, and the room it was drawn in.
    private static func noteRing(_ ring: Int, _ radii: CGSize, _ plan: Plan) {
        guard ring == 0 else { return }
        SuperDropMapProbe.ring = ["width": Double(radii.width * 2), "height": Double(radii.height * 2), "canvasWidth": Double(plan.canvas.width), "canvasHeight": Double(plan.canvas.height), "x": Double(plan.center.x), "y": Double(plan.center.y)]
    }

    /// The rings, with a gap where a node and its words are: no stroke runs through a name.
    private func rings(plan: Plan, avoiding blocks: [CGRect]) -> some View {
        ZStack {
            ForEach(0..<plan.rings, id: \.self) { ring in
                let r = plan.radii(ring: ring)
                let _ = Self.noteRing(ring, r, plan)
                Ellipse()
                    .stroke(.quaternary, lineWidth: 1)
                    .frame(width: r.width * 2, height: r.height * 2)
                    .position(plan.center)
            }
        }
        .mask {
            ZStack {
                Rectangle().fill(.white)
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, rect in
                    RoundedRectangle(cornerRadius: 18)
                        .frame(width: rect.width + 8, height: rect.height + 8)
                        .position(x: rect.midX, y: rect.midY)
                        .blendMode(.destinationOut)
                }
            }
            .compositingGroup()
        }
        .accessibilityHidden(true)
    }

    // MARK: nodes

    /// "Mac · IASV…OCI3 · [cable] Cable" (§15.1): the road with its SF Symbol, in plain words, when it can be told.
    private func subtitleText(_ subtitle: String, road: SuperDropRoadKind?) -> Text {
        guard let road, let word = road.word, let symbol = road.symbol else { return Text(subtitle) }
        return Text(subtitle + " · ") + Text(Image(systemName: symbol)) + Text(" " + word)
    }

    private func node(id: SuperDropID, name: String, system: String, subtitle: String, diameter: CGFloat, isMe: Bool, road: SuperDropRoadKind? = nil, colour: String? = nil, lastSeen: Date? = nil, anotherNetwork: Bool = false, through: String? = nil) -> some View {
        let selected = service.selected == id
        let offline = lastSeen != nil
        return Button {
            // NB11 (§18.3): while the map asks which computer, a click on one sends what was picked
            if !isMe, SuperDropChooseMode.shared.isActive {
                service.select(id)
                SuperDropChooseMode.shared.choose(id)
                return
            }
            service.select(isMe ? nil : id)
        } label: {
            VStack(spacing: 6) {
                SuperDropPicture(id: id, colour: colour, grey: offline)  // a computer that is away is grey (§17.3)
                    .frame(width: diameter * 0.52, height: diameter * 0.52)
                    .frame(width: diameter, height: diameter)
                    .modifier(DiscBackground(selected: selected, isMe: isMe))
                    .overlay {
                        // NB13 (§20.9): heard by Bluetooth, not on this network: a dotted outline
                        if anotherNetwork {
                            Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [3, 4])).padding(-3)
                        }
                    }
                HStack(spacing: 4) {
                    Text(name)
                        .font(isMe ? .headline : .subheadline.weight(.medium))
                        .foregroundStyle(offline ? Color.secondary : Color.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !isMe, SuperDropTrust.shared.isTrusted(id) {
                        SuperDropTrustedSeal()
                            .accessibilityIdentifier("superdrop.trusted:\(id.string)")
                    }
                }
                (anotherNetwork ? Text(String(localized: "On another network")) : through.map { Text(SuperDropPassOnText.reachedThrough($0)) } ?? lastSeen.map { Text(SuperDropLastSeen.text(since: $0, now: service.clock)) } ?? subtitleText(subtitle, road: road))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 150)
            .opacity(!isMe && SuperDropTrust.shared.isBlocked(id) ? 0.45 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // the lines under this Mac's node are elements of their own, siblings of the node (`ownLines`), never children of it
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(nodeLabel(id: id, name: name, system: system, isMe: isMe, road: road, lastSeen: lastSeen, anotherNetwork: anotherNetwork, through: through))
        .accessibilityActions {
            if !isMe { nodeActions(id: id, offline: offline) }
        }
        .accessibilityIdentifier(isMe ? "superdrop.me" : "superdrop.peer:\(id.string)")
        .modifier(NodeDrop(id: id, isMe: isMe))
        .contextMenu {
            if isMe {
                SuperDropMeMenu()
            } else if let peer = service.peers.first(where: { $0.id == id }) {
                SuperDropNodeMenu(peer: peer, service: service)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(String(localized: "ID \(id.string)"))
    }

    /// NB9 (§16.1) and NB12 (§19.4): the two lines under this computer's own node, what it shows of itself on this network and where other computers reach it by typing. They hang under
    /// the words, are no part of the node's layout (the map's room is what it was; the ring strokes still give way to them, `blocks`) and are **two elements of their own, each with its own
    /// identifier** — as children of the node SwiftUI joined their identifiers ("a-b"), so a test (and VoiceOver) could not tell them apart.
    @ViewBuilder private func ownLines(below disc: CGPoint, diameter: CGFloat) -> some View {
        let address = service.myAddressText
        let lines = CGFloat(address == nil ? 1 : 2)
        VStack(spacing: 0) {
            Text(SuperDropVisibilityCenter.shared.stateText)
                .font(.caption)
                // orange only while the question is open (a new network nobody answered yet); a choice the person made is plain secondary text
                .foregroundStyle(SuperDropVisibilityCenter.shared.isNew ? Color.orange : Color.secondary)
                .lineLimit(1)
                .frame(height: Self.stateHeight)
                .accessibilityLabel(SuperDropVisibilityCenter.shared.stateText)
                .accessibilityIdentifier("superdrop.me.state")
            if let address {
                Text(String(localized: "Address: \(address)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(height: Self.stateHeight)
                    .help(String(localized: "Type this address on the other computer to connect to this one."))
                    .contextMenu {
                        Button(String(localized: "Copy Address")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(address, forType: .string)
                        }
                    }
                    .accessibilityLabel(String(localized: "Address: \(address)"))
                    .accessibilityIdentifier("superdrop.me.address")
            }
        }
        .frame(maxWidth: 230)
        .position(x: disc.x, y: disc.y + diameter / 2 + Self.labelHeight + lines * Self.stateHeight / 2)
    }

    /// "OFFICE-PC, Windows, ID IASV…OCI3, trusted" (VoiceOver); a blocked one says so, a lookalike carries its warning.
    private func nodeLabel(id: SuperDropID, name: String, system: String, isMe: Bool, road: SuperDropRoadKind? = nil, lastSeen: Date? = nil, anotherNetwork: Bool = false, through: String? = nil) -> String {
        // this Mac's node says who can see it (NB9, §17.4)
        if isMe { return String(localized: "\(name), this Mac, ID \(id.shortString), \(SuperDropVisibilityCenter.shared.stateText)") }
        var label = String(localized: "\(name), \(system), ID \(id.shortString)")
        if let word = road?.word { label += ", " + String(localized: "reached over \(word)") }
        let trust = SuperDropTrust.shared
        if trust.isTrusted(id) { label += ", " + String(localized: "trusted") }
        if trust.isBlocked(id) { label += ", " + String(localized: "blocked") }
        if let compat = service.incompatibility(of: id) { label += ", " + compat.subtitle.lowercasedFirst }
        if service.addedByAddress.contains(id) { label += ", " + String(localized: "added by address") }
        if let warning = trust.lookalike(of: id, name: name) { label += ", " + SuperDropTrustText.lookalikeWarning(trustedName: warning) }
        if let through { label += ", " + SuperDropPassOnText.reachedThrough(through).lowercasedFirst }
        if anotherNetwork {
            label += ", " + String(localized: "on another network, so files can’t be sent to it")
        } else if let lastSeen {
            label += ", " + SuperDropLastSeen.text(since: lastSeen, now: service.clock).lowercasedFirst
            label += ", " + String(localized: "not on this network now, so files can’t be sent to it")
        }
        if let words = SuperDropBluetoothCenter.shared.distanceWords(of: id) { label += ", " + words }
        return label
    }

    /// The screen reader's actions on a computer (§17.4): the same things as its menu, and the steps that stand for the drag.
    @ViewBuilder private func nodeActions(id: SuperDropID, offline: Bool) -> some View {
        ForEach(SuperDropArrange.actions(for: id, offline: offline), id: \.title) { action in
            Button(action.title) { action.run() }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text(String(localized: "Looking for computers…")).font(.title3.weight(.medium))
            // what the network said, in plain words (Local Network refused, no network…), else the invitation
            Text(service.problem ?? String(localized: "Open Super Drop on another computer on this network."))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 360)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))  // the rings run behind it, not through the words
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("superdrop.empty")
    }

    static func systemName(_ os: SuperDropOS) -> String {
        switch os {
        case .mac: String(localized: "Mac")
        case .windows: String(localized: "Windows")
        case .other: String(localized: "Computer")
        }
    }

    /// Drag a computer and it stays where it is dropped (NB10, §17.1): the place is angle and distance from this Mac, so it survives a resize.
    /// A drop on another computer (or on this one) settles on the nearest free place (§17.2).
    private func dragGesture(for peer: SuperDropPeer, plan: Plan) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                let start = plan.point(of: peer)
                dragging = Dragging(id: peer.id, point: CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height))
            }
            .onEnded { value in
                let start = plan.point(of: peer)
                let end = CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height)
                dragging = nil
                let geometry = SuperDropArrangement(shrink: Double(plan.shrink))
                let wanted = geometry.placement(at: SuperDropPoint(x: Double(end.x - plan.center.x), y: Double(end.y - plan.center.y)))
                service.select(peer.id)
                service.place(peer.id, wanted: wanted, shrink: Double(plan.shrink))
            }
    }

    /// An arrow: walks the computers; with ⌥⇧ it moves the picked computer one step (§17.4).
    private func arrow(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers.contains(.option), press.modifiers.contains(.shift) {
            guard let id = service.selected else { return .ignored }
            let step: SuperDropArrange.Step
            switch press.key {
            case .leftArrow: step = .left
            case .rightArrow: step = .right
            case .upArrow: step = .up
            default: step = .down
            }
            return SuperDropArrange.move(id, step) ? .handled : .ignored
        }
        return move(by: press.key == .leftArrow || press.key == .upArrow ? -1 : 1)
    }

    /// ← ↑ and → ↓ walk the computers in the order of their places.
    private func move(by step: Int) -> KeyPress.Result {
        let ids = service.peers.map(\.id)
        guard !ids.isEmpty else { return .ignored }
        let index = service.selected.flatMap { ids.firstIndex(of: $0) }
        let next = index.map { ($0 + step + ids.count) % ids.count } ?? (step > 0 ? 0 : ids.count - 1)
        service.select(ids[next])
        return .handled
    }
}

/// The disc behind a computer's picture: glass on macOS 26 (it floats over the map), the material of a card before.
private struct DiscBackground: ViewModifier {
    let selected: Bool
    let isMe: Bool

    func body(content: Content) -> some View {
        let ring = Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .circle).overlay(ring)
        } else {
            content.background(.regularMaterial, in: .circle).overlay(Circle().strokeBorder(.separator, lineWidth: 0.5)).overlay(ring)
        }
    }
}

/// A computer's picture (rule book §4): a 5 × 5 mirrored pattern in one of eight system colours, both made from the ID alone, so every
/// app draws the same picture for the same computer.
struct SuperDropPicture: View {
    let id: SuperDropID
    /// NB10 (§17.6): the colour the computer chose for itself (one of the eight hue names); the pattern stays the ID's.
    var colour: String?
    /// A computer that is away: the same pattern in grey (drawn grey, not filtered: a filter is not applied by every renderer).
    var grey = false

    init(id: SuperDropID, colour: String? = nil, grey: Bool = false) {
        self.id = id
        self.colour = colour
        self.grey = grey
    }

    var body: some View {
        let picture = SuperDropIdenticon(id: id, chosen: colour)
        Canvas { context, size in
            let cell = min(size.width, size.height) / 5
            let origin = CGPoint(x: (size.width - cell * 5) / 2, y: (size.height - cell * 5) / 2)
            for (row, line) in picture.cells.enumerated() {
                for (column, on) in line.enumerated() where on {
                    let rect = CGRect(x: origin.x + CGFloat(column) * cell, y: origin.y + CGFloat(row) * cell, width: cell, height: cell)
                    context.fill(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: cell * 0.18), with: .color(grey ? Color.gray : Self.color(picture.drawnHueIndex)))
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// The eight named system colours of `SuperDropIdenticon.hueNames`.
    static func color(_ index: Int) -> Color {
        [Color.red, .orange, .yellow, .green, .teal, .blue, .purple, .pink][index % 8]
    }
}


/// NB9 (§16.5): a network this Mac has not seen. Super Drop starts as **Nobody** there; the line asks once, and the answer is remembered for that network.
struct SuperDropNetworkLine: View {
    let visibility: SuperDropVisibilityCenter

    var body: some View {
        if visibility.isNew {
            HStack(spacing: 10) {
                Image(systemName: "wifi.router")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("New network. Who can see this Mac here?")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.network-line.text")
                Spacer(minLength: 8)
                ForEach(SuperDropVisibility.allCases, id: \.self) { mode in
                    Button(mode.choiceText) { visibility.choose(mode) }
                        .controlSize(.small)
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityIdentifier("superdrop.network-line.\(mode.rawValue)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "New network"))
            .accessibilityIdentifier("superdrop.network-line")
        }
    }
}

/// NB9 (§16.6): the folder the person chose for received files cannot be used; files go to Downloads. Told once.
struct SuperDropReceiveFolderLine: View {
    let receive: SuperDropReceiveCenter

    var body: some View {
        if let text = receive.noticeText {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.questionmark")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(verbatim: text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.receive-line.text")
                Spacer(minLength: 8)
                Button {
                    receive.dismissNotice()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help(String(localized: "Hide this"))
                .accessibilityLabel(String(localized: "Hide this"))
                .accessibilityIdentifier("superdrop.receive-line.dismiss")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Received files"))
            .accessibilityIdentifier("superdrop.receive-line")
        }
    }
}

/// NB3: the one line under the map about notifications. Never a surprise: the system asks for permission only when **Allow Notifications**
/// is pressed. Dismissible (the choice is remembered); not shown once notifications are allowed.
struct SuperDropNotificationsLine: View {
    let notifications: SuperDropNotifications

    var body: some View {
        let kind = notifications.line
        if kind != .none {
            HStack(spacing: 10) {
                Image(systemName: kind == .allow ? "bell.badge" : "bell.slash")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(
                    kind == .allow
                        ? String(localized: "Answer from anywhere: get a notification when someone sends you files.")
                        : String(localized: "Notifications are off for Super Explorer, so questions wait here.")
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("superdrop.notifications-line.text")
                Spacer(minLength: 8)
                if kind == .allow {
                    Button(String(localized: "Allow Notifications")) { notifications.requestPermission() }
                        .controlSize(.small)
                        .accessibilityIdentifier("superdrop.notifications-line.allow")
                } else {
                    Button(String(localized: "Open Notification Settings")) { notifications.openSettings() }
                        .controlSize(.small)
                        .accessibilityIdentifier("superdrop.notifications-line.open-settings")
                }
                Button {
                    notifications.dismissLine()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help(String(localized: "Hide this"))
                .accessibilityLabel(String(localized: "Hide this"))
                .accessibilityIdentifier("superdrop.notifications-line.dismiss")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Notifications"))
            .accessibilityIdentifier("superdrop.notifications-line")
        }
    }
}


/// NB3b: the second line under the map, asked once: "Receive files even when Super Explorer is closed." It waits until the notifications line
/// is answered or dismissed (one line at a time), disappears for good once it is turned on or dismissed, and starts nothing until
/// **Turn On** is pressed. The same switch is in Settings ▸ Super Drop.
/// NB13 (§20.8–§20.9): the one-line offer to use Bluetooth, the line that says why it does not work, and the offer to arrange by distance.
struct SuperDropBluetoothLines: View {
    let bluetooth: SuperDropBluetoothCenter

    var body: some View {
        if bluetooth.bluetoothOfferShown {
            line(
                symbol: "dot.radiowaves.left.and.right", id: "superdrop.bluetooth-line",
                text: String(localized: "Use Bluetooth to arrange the map by how far the computers really are. No name is sent."),
                buttonTitle: String(localized: "Turn On"), buttonID: "superdrop.bluetooth-line.turn-on", action: { bluetooth.setEnabled(true) },
                dismiss: { bluetooth.dismissOffer() })
        }
        if let problem = bluetooth.problemText {
            line(
                symbol: "exclamationmark.triangle", id: "superdrop.bluetooth-problem", text: problem,
                buttonTitle: bluetooth.problemIsPermission ? String(localized: "Open Bluetooth Settings") : nil, buttonID: "superdrop.bluetooth-problem.open-settings",
                action: { bluetooth.openPrivacySettings() }, dismiss: nil)
        }
        if bluetooth.arrangeOfferShown {
            line(
                symbol: "scope", id: "superdrop.arrange-offer", text: String(localized: "Bluetooth can put the computers on the map where they really are."),
                buttonTitle: String(localized: "Arrange by Distance"), buttonID: "superdrop.arrange-by-distance", action: { bluetooth.setArrangeByDistance(true) },
                dismiss: { bluetooth.dismissArrangeOffer() })
        }
    }

    private func line(symbol: String, id: String, text: String, buttonTitle: String?, buttonID: String, action: @escaping () -> Void, dismiss: (() -> Void)?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id + ".text")
            Spacer(minLength: 8)
            if let buttonTitle {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
                    .accessibilityIdentifier(buttonID)
            }
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help(String(localized: "Hide this"))
                    .accessibilityLabel(String(localized: "Hide this"))
                    .accessibilityIdentifier(id + ".dismiss")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }
}

struct SuperDropBackgroundLine: View {
    let background: SuperDropBackground
    let notifications: SuperDropNotifications

    var body: some View {
        if background.lineShown(notificationsLine: notifications.line) {
            HStack(spacing: 10) {
                Image(systemName: "menubar.arrow.up.rectangle")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Receive files even when Super Explorer is closed. A small icon stays in the menu bar.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.background-line.text")
                Spacer(minLength: 8)
                Button(String(localized: "Turn On")) { background.set(true) }
                    .controlSize(.small)
                    .accessibilityIdentifier("superdrop.background-line.turn-on")
                Button {
                    background.dismissLine()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help(String(localized: "Hide this"))
                .accessibilityLabel(String(localized: "Hide this"))
                .accessibilityIdentifier("superdrop.background-line.dismiss")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Receive when closed"))
            .accessibilityIdentifier("superdrop.background-line")
        }
    }
}

/// NB15 (§22.1): Bluetooth is on and Super Explorer does not run in the background: one question, asked once. Turn On is NB3b's own path (the login item,
/// its approval line); macOS is told beforehand that it may ask a second time, for the helper.
struct SuperDropReadyOffer: View {
    let background: SuperDropBackground
    let notifications: SuperDropNotifications

    var body: some View {
        if background.readyOfferShown(notificationsLine: notifications.line) {
            HStack(spacing: 10) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep the map ready while Super Explorer is closed?")
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("superdrop.ready-offer.title")
                    Text("A small helper receives files and keeps Bluetooth watch. macOS may ask once more, for Super Drop.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("superdrop.ready-offer.text")
                }
                Spacer(minLength: 8)
                Button(String(localized: "Turn On")) { background.set(true) }
                    .controlSize(.small)
                    .accessibilityIdentifier("superdrop.ready-offer.turn-on")
                Button {
                    background.dismissReadyOffer()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help(String(localized: "Hide this"))
                .accessibilityLabel(String(localized: "Hide this"))
                .accessibilityIdentifier("superdrop.ready-offer.dismiss")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Keep the map ready"))
            .accessibilityIdentifier("superdrop.ready-offer")
        }
    }
}

/// What the map drew last, for the tests.
enum SuperDropMapProbe {
    static var ring: [String: Double] = [:]
    /// NB10: the ring shrink the map was drawn at (the keyboard and VoiceOver steps use the same geometry) and where each computer's disc is, relative to this Mac's.
    static var shrink: Double = 1
    static var points: [String: [Double]] = [:]
}

nonisolated extension String {
    /// "Last seen 2 hours ago" → "last seen 2 hours ago", for the middle of a sentence.
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}


/// NB11 (§18.2): files dropped on a computer's node are sent to it (a copy); the node wears the accent frame while it would take them.
private struct NodeDrop: ViewModifier {
    let id: SuperDropID
    let isMe: Bool

    func body(content: Content) -> some View {
        if isMe {
            content
        } else {
            content
                .onDrop(of: [UTType.fileURL], delegate: SuperDropComputerDrop(id: id))
                .overlay { SuperDropDropLightFrame(id: id, cornerRadius: 16) }
        }
    }
}
