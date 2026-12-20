import AppKit
import SuperExplorerCore
import SwiftUI
import UniformTypeIdentifiers

/// NB11 (rule book §18): send from anywhere in the app. Every way in (the right-click menu, File ▸, a drop on a sidebar row or a node of the
/// map, the Drop Stack, the choose mode) ends in the one send path, `SuperDropSend.send`: no new wire message, trust, limits, roads, lines
/// and resume hold as they are. A drop is always a copy.
@MainActor
enum SuperDropSendAnywhere {
    /// The computers a menu or a list may offer, in §18.1's order, from what the map knows now.
    static func list(limit: Int) -> SuperDropMenuList.Result {
        let trust = SuperDropTrust.shared
        let candidates = SuperDropService.shared.peers.map {
            SuperDropMenuList.Candidate(id: $0.id, name: $0.hello.name, isTrusted: trust.isTrusted($0.id), isBlocked: trust.isBlocked($0.id), lastSeen: $0.lastSeen)
        }
        return SuperDropMenuList.build(candidates, limit: limit)
    }

    /// Can this computer take a send right now? (Announcing, not blocked, not this Mac.)
    static func canSend(to id: SuperDropID) -> Bool {
        guard let peer = SuperDropService.shared.peers.first(where: { $0.id == id }) else { return false }
        return !peer.isOffline && !SuperDropTrust.shared.isBlocked(id) && SuperDropService.shared.incompatibility(of: id) == nil
    }

    /// The one entry for every way in. False when nothing was sent (a grey or blocked computer, nothing sendable). A refusal that the person
    /// asked for with a click (not a drop, which is refused by its cursor) says why in words (§18.5).
    @discardableResult
    static func send(_ files: [URL], to id: SuperDropID, via way: String) -> Bool {
        let items = SuperDropSendable.items(files)
        guard !items.isEmpty, canSend(to: id), let peer = SuperDropService.shared.peers.first(where: { $0.id == id }) else {
            log.append(["way": way, "to": id.string, "sent": false, "count": items.count])
            if way != "drop" { explainRefusal(items: items, to: id) }
            return false
        }
        SuperDropSend.send(items, to: peer)
        log.append(["way": way, "to": id.string, "sent": true, "count": items.count, "names": items.map(\.lastPathComponent)])
        return true
    }

    /// What the last refusal said (test state).
    private(set) static var lastRefusal: [String: String] = [:]

    private static func explainRefusal(items: [URL], to id: SuperDropID) {
        let peer = SuperDropService.shared.peers.first { $0.id == id }
        let name = peer.map { SuperDropHistoryText.plain($0.hello.name) } ?? String(localized: "That computer")
        let title: String
        let detail: String
        if items.isEmpty {
            title = String(localized: "There is nothing to send")
            detail = String(localized: "Super Drop sends files, folders and packages. Links and items that can’t be read are left out.")
        } else if SuperDropTrust.shared.isBlocked(id) {
            title = String(localized: "“\(name)” is blocked")
            detail = String(localized: "Unblock it in Settings ▸ Super Drop to send files to it.")
        } else if let reason = SuperDropService.shared.incompatibility(of: id) {
            title = String(localized: "“\(name)” needs an update")
            detail = reason.reason(name: name)
        } else {
            title = String(localized: "“\(name)” can’t be reached right now")
            detail = String(localized: "Super Drop sends only to a computer that is on the map and announcing itself. Try again when it is back.")
        }
        lastRefusal = ["title": title, "detail": detail]
        PlainAlert.present(on: AppServices.shared.windows.focused?.window, title: title, detail: detail, buttons: [String(localized: "OK")], style: .informational) { _ in }
    }

    /// What a test may read: every way in that was used, in order.
    private(set) static var log: [[String: Any]] = []

    /// A selection that may hold something to send. Cheap (no disk): a menu asks it on every key press; the send itself re-checks the files.
    static func mayHaveSendable(_ selection: [FileEntry]) -> Bool { selection.contains { !$0.isSymlink } }

    // MARK: the lines

    /// The computers as lines (the right-click menu's submenu): trusted first with a check, grey ones dimmed, then Other Computers… and Open Super Drop.
    static func lines(idPrefix: String, files: @escaping @MainActor () -> [URL], context: WindowContext?) -> [ContextMenuLine] {
        let result = list(limit: SuperDropMenuList.menuCap)
        var lines: [ContextMenuLine] = []
        if !SuperDropService.shared.isInUse {
            // never used: no word about who is nearby (nobody has looked), and this builds nothing of Bonjour — only "Open Super Drop" starts it
        } else if result.isEmpty {
            lines.append(ContextMenuLine(id: "\(idPrefix).nobody", title: SuperDropSendText.nobodyNearby, isEnabled: false))
        } else {
            for entry in result.entries {
                lines.append(
                    ContextMenuLine(
                        id: "\(idPrefix).to:\(entry.id.string)", title: entry.name, state: entry.isTrusted ? .on : .off, isEnabled: entry.isEnabled && SuperDropService.shared.incompatibility(of: entry.id) == nil,
                        run: { send(files(), to: entry.id, via: "menu") }))
            }
            lines.append(
                ContextMenuLine(id: "\(idPrefix).others", title: SuperDropSendText.otherComputers, run: { SuperDropChooseMode.shared.begin(files(), in: context) }))
        }
        if !lines.isEmpty { lines.append(.separator(id: "\(idPrefix).sep")) }
        lines.append(ContextMenuLine(id: "\(idPrefix).open", title: SuperDropSendText.openSuperDrop, run: { SuperDropActions.open(in: context) }))
        return lines
    }
}

// MARK: choose mode

/// §18.3: the map asks which computer, with the files already picked. A click (or Return) on a computer sends; Esc or Cancel ends it.
@MainActor
@Observable
final class SuperDropChooseMode {
    static let shared = SuperDropChooseMode()

    private(set) var files: [URL] = []
    var isActive: Bool { !files.isEmpty }
    var names: [String] { files.map(\.lastPathComponent) }
    var strip: String { SuperDropSendText.chooseStrip(names: names) }
    @ObservationIgnored private(set) var chosen = 0

    private init() {}

    func begin(_ urls: [URL], in context: WindowContext?) {
        let items = SuperDropSendable.items(urls)
        guard !items.isEmpty else { return }
        files = items
        SuperDropActions.open(in: context)
        SuperDropHistoryPage.shared.isShown = false
    }

    func cancel() { files = [] }

    /// Sends to `id` and leaves the mode. A grey or blocked computer is not a choice: the mode stays.
    @discardableResult
    func choose(_ id: SuperDropID) -> Bool {
        guard isActive else { return false }
        guard SuperDropSendAnywhere.canSend(to: id) else {
            SuperDropSendAnywhere.send(files, to: id, via: "choose")  // refused, with words; the mode stays
            return false
        }
        let picked = files
        files = []
        chosen += 1
        return SuperDropSendAnywhere.send(picked, to: id, via: "choose")
    }
}

/// The strip above the map in choose mode.
struct SuperDropChooseStrip: View {
    var body: some View {
        let mode = SuperDropChooseMode.shared
        if mode.isActive {
            HStack(spacing: 10) {
                Image(systemName: "paperplane").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(mode.strip).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("superdrop.choose.text")
                Spacer(minLength: 8)
                Button(String(localized: "Cancel")) { mode.cancel() }
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("superdrop.choose.cancel")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(mode.strip)
            .accessibilityIdentifier("superdrop.choose.strip")
        }
    }
}

// MARK: dropping on a computer

/// Which computer the drag in flight is over, and whether it would take it (the node / row lights while it does).
@MainActor
@Observable
final class SuperDropDropLight {
    static let shared = SuperDropDropLight()
    private(set) var target: SuperDropID?
    private(set) var accepts = false
    @ObservationIgnored private(set) var entered = 0
    private init() {}

    func enter(_ id: SuperDropID, accepts: Bool) {
        target = id
        self.accepts = accepts
        entered += 1
    }

    func exit(_ id: SuperDropID) {
        if target == id { target = nil }
    }

    func isLit(_ id: SuperDropID) -> Bool { target == id && accepts }
}

/// §18.2: files dropped ON a computer (a sidebar row, a node of the map) are sent to it. **Always a copy**: the cursor says copy, the source is
/// told "copy", and nothing of the sender's is moved, trashed or journaled. A grey, blocked or own computer, or nothing sendable, refuses.
@MainActor
struct SuperDropComputerDrop: DropDelegate {
    let id: SuperDropID

    /// Asked on every pointer move: what the drag in flight holds is looked at once per drag (the pasteboard's change count moves with each drag),
    /// never `lstat`ed again for every move (D1's rule: 1,000 files stay instant). The drop itself looks again.
    private static var cache: (token: Int, hasItems: Bool)?
    private var hasItems: Bool {
        let token = FileDrop.shared.dragPasteboard.changeCount
        if let cached = Self.cache, cached.token == token { return cached.hasItems }
        let found = !SuperDropSendable.items(FileDrop.shared.currentDrag().urls).isEmpty
        Self.cache = (token, found)
        return found
    }
    private var accepts: Bool { SuperDropSendAnywhere.canSend(to: id) && hasItems }

    func validateDrop(info: DropInfo) -> Bool { accepts }

    func dropEntered(info: DropInfo) { SuperDropDropLight.shared.enter(id, accepts: accepts) }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: accepts ? .copy : .forbidden) }

    func dropExited(info: DropInfo) { SuperDropDropLight.shared.exit(id) }

    func performDrop(info: DropInfo) -> Bool {
        SuperDropDropLight.shared.exit(id)
        return SuperDropSendAnywhere.send(FileDrop.shared.currentDrag().urls, to: id, via: "drop")
    }
}

/// The accent frame a node or row wears while a drag that it would take is over it.
struct SuperDropDropLightFrame: View {
    let id: SuperDropID
    var cornerRadius: CGFloat = 8

    var body: some View {
        if SuperDropDropLight.shared.isLit(id) {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: Drop Stack

/// The Drop Stack card's "Send with Super Drop" menu: the same computers, sending what the stack holds. A copy: the stack keeps its items.
struct SuperDropStackSendMenu: View {
    let roots: () -> [URL]
    let enabled: Bool

    var body: some View {
        let result = SuperDropSendAnywhere.list(limit: SuperDropMenuList.menuCap)
        Menu {
            if result.isEmpty {
                Text(SuperDropSendText.nobodyNearby)
            } else {
                ForEach(result.entries) { entry in
                    Button {
                        SuperDropSendAnywhere.send(roots(), to: entry.id, via: "dropstack")
                    } label: {
                        Text(entry.name)
                        if entry.isTrusted { Image(systemName: "checkmark") }
                    }
                    .disabled(!entry.isEnabled)
                }
                Divider()
                Button(SuperDropSendText.otherComputers) { SuperDropChooseMode.shared.begin(roots(), in: AppServices.shared.windows.focused?.context) }
            }
        } label: {
            Text(SuperDropSendText.submenuTitle)
        }
        .controlSize(.small)
        .menuStyle(.button)
        .disabled(!enabled)
        .accessibilityIdentifier("dropstack.send")
    }
}

// MARK: the feature

final class SuperDropSendAnywhereFeature: Feature {
    private static let symbol = "paperplane"

    override class func register(in app: AppRegistry) {
        // right-click ▸ Send with Super Drop ▸ computer: next to Share (rule book §18.1)
        app.contextMenuItems.add(
            .lines(
                id: "superdrop.send", order: 11, group: ContextMenuGroup.clipboard, when: { SuperDropSendAnywhere.mayHaveSendable($0.selection) }
            ) { ctx in
                let urls = ctx.selection.map(\.url)
                let window = ctx.window
                return [
                    ContextMenuLine(
                        id: "superdrop.send.menu", title: SuperDropSendText.submenuTitle, symbol: symbol,
                        submenu: SuperDropSendAnywhere.lines(idPrefix: "superdrop.send", files: { urls }, context: window))
                ]
            })

        // File ▸ Send with Super Drop ▸ …: slots for the computers (a submenu's lines are commands), the same list as the right-click menu
        let submenu = SuperDropSendText.submenuTitle
        func slotPlacement(_ order: Int, group: Int = 45) -> MenuPlacement { MenuPlacement(menu: .file, group: group, order: order, submenu: submenu) }
        func entry(_ number: Int) -> SuperDropMenuList.Entry? {
            let result = SuperDropSendAnywhere.list(limit: SuperDropMenuList.menuCap)
            return result.entries.indices.contains(number - 1) ? result.entries[number - 1] : nil
        }
        func files(_ ctx: CommandContext) -> [URL] { ctx.selection.map(\.url) }
        for number in 1...SuperDropMenuList.menuCap {
            app.commands.add(
                Command(
                    id: "superdrop.send-to.\(number)", order: 507 + number, title: String(localized: "Computer \(number)"),
                    menu: slotPlacement(number),
                    when: { ctx in SuperDropSendAnywhere.mayHaveSendable(ctx.selection) && entry(number)?.isEnabled == true },
                    checked: { _ in entry(number)?.isTrusted == true },
                    menuTitle: { _ in entry(number)?.name ?? "" },
                    menuHidden: { _ in entry(number) == nil },
                    run: { ctx in
                        if let target = entry(number) { SuperDropSendAnywhere.send(files(ctx), to: target.id, via: "file-menu") }
                    }))
        }
        app.commands.add(
            Command(
                id: "superdrop.send-nobody", order: 530, title: SuperDropSendText.nobodyNearby, menu: slotPlacement(20),
                when: { _ in false }, menuHidden: { _ in !SuperDropService.shared.isInUse || !SuperDropSendAnywhere.list(limit: 1).isEmpty }, run: { _ in }))
        app.commands.add(
            Command(
                id: "superdrop.send-others", order: 531, title: SuperDropSendText.otherComputers, menu: slotPlacement(1, group: 49),
                when: { ctx in SuperDropSendAnywhere.mayHaveSendable(ctx.selection) && !SuperDropSendAnywhere.list(limit: 1).isEmpty },
                menuHidden: { _ in SuperDropSendAnywhere.list(limit: 1).isEmpty },
                run: { ctx in SuperDropChooseMode.shared.begin(files(ctx), in: ctx.window) }))
        app.commands.add(
            Command(
                id: "superdrop.send-open", order: 532, title: SuperDropSendText.openSuperDrop, menu: slotPlacement(2, group: 49),
                runWithoutWindow: { SuperDropActions.open(in: nil) }, run: { ctx in SuperDropActions.open(in: ctx.window) }))

        // "Send with Super Drop…": the choose mode for the selection (File menu and the palette; no shortcut)
        app.commands.add(
            Command(
                id: "superdrop.send-choose", order: 533, title: SuperDropSendText.chooseCommandTitle, menu: .file(44, order: 1), symbol: symbol,
                when: { ctx in SuperDropSendAnywhere.mayHaveSendable(ctx.selection) },
                run: { ctx in SuperDropChooseMode.shared.begin(files(ctx), in: ctx.window) }))
        // Esc leaves the choose mode (a line of the strip is the other way)
        var cancel = Command(
            id: "superdrop.choose-cancel", order: 534, title: String(localized: "Cancel Choosing a Computer"), keys: KeyChord("escape"),
            when: { _ in SuperDropChooseMode.shared.isActive }, run: { _ in SuperDropChooseMode.shared.cancel() })
        cancel.runWithoutWindow = { SuperDropChooseMode.shared.cancel() }
        app.commands.add(cancel)

        // the history page (View ▸ and the palette)
        var history = Command(
            id: "superdrop.show-history", order: 535, title: String(localized: "Show Super Drop History"), menu: .view(46, order: 3), symbol: "clock",
            run: { ctx in SuperDropHistoryActions.show(in: ctx.window) })
        history.runWithoutWindow = { SuperDropHistoryActions.show(in: nil) }
        app.commands.add(history)

        // the sidebar: the computers under the Super Drop row, trusted first, at most eight, then "More…" (rule book §18.2)
        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "superdrop-computers", order: 12, title: String(localized: "Computers"),
                content: .items { _ in
                    let result = SuperDropSendAnywhere.list(limit: SuperDropMenuList.sidebarCap)
                    var rows = result.entries.map { entry in
                        SidebarItem(
                            id: "superdrop-computer:\(entry.id.string)", title: entry.name, symbol: entry.isTrusted ? "checkmark.seal" : "desktopcomputer",
                            accessibilityID: "sidebar.superdrop.computer:\(entry.id.string)",
                            activate: { ctx in
                                SuperDropActions.open(in: ctx)
                                SuperDropService.shared.select(entry.id)
                            },
                            isDimmed: !entry.isEnabled,
                            help: entry.lastSeen.map { SuperDropLastSeen.text(since: $0, now: SuperDropService.shared.clock) }
                                ?? String(localized: "Drop files here to send them to \(entry.name)"),
                            fileDrop: { _ in SuperDropComputerDrop(id: entry.id) },
                            isDropTarget: { SuperDropDropLight.shared.isLit(entry.id) })
                    }
                    if result.hidden > 0 {
                        rows.append(
                            SidebarItem(
                                id: "superdrop-more", title: SuperDropSendText.more, symbol: "ellipsis.circle", accessibilityID: "sidebar.superdrop.more",
                                activate: { SuperDropActions.open(in: $0) }))
                    }
                    return rows
                },
                hidesWhenEmpty: true,
                isOff: { !SuperDropService.shared.isInUse }))

        if AppServices.shared.environment.isE2E {
            // the Drop Stack's menu and the history's button are SwiftUI controls whose menus / cells a test cannot press: these run what they run.
            // `<userData>/e2e-superdrop-job.json`: {"id": "<computer id>"} for the stack, {"id": "<history entry id>"} for Show in Folder
            func job() -> String? {
                let url = AppServices.shared.environment.userData.appendingPathComponent("e2e-superdrop-job.json")
                guard let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
                try? FileManager.default.removeItem(at: url)
                return json["id"] as? String
            }
            let sendStack: @MainActor () -> Void = {
                guard let text = job(), let id = SuperDropID.parse(text) else { return }
                SuperDropSendAnywhere.send(DropStackStore.shared.roots.map { URL(fileURLWithPath: $0) }, to: id, via: "dropstack")
            }
            var stack = Command(id: "superdrop.test.stack-send", order: 540, title: "Send the Drop Stack (test)") { _ in sendStack() }
            stack.runWithoutWindow = sendStack
            app.commands.add(stack)
            let showEntry: @MainActor () -> Void = {
                guard let text = job(), let entry = SuperDropHistory.shared.entries().first(where: { $0.id == text }) else { return }
                SuperDropHistory.shared.show(entry)
            }
            var show = Command(id: "superdrop.test.history-show", order: 541, title: "Show history entry in folder (test)") { _ in showEntry() }
            show.runWithoutWindow = showEntry
            app.commands.add(show)
        }

        app.testState.add(TestStateContribution(id: "superdrop-send") { SuperDropSendAnywhereFeature.snapshot() })
    }

    @MainActor static func snapshot() -> [String: Any] {
        let mode = SuperDropChooseMode.shared
        let result = SuperDropSendAnywhere.list(limit: SuperDropMenuList.menuCap)
        let sidebar = SuperDropSendAnywhere.list(limit: SuperDropMenuList.sidebarCap)
        let light = SuperDropDropLight.shared
        let history = SuperDropHistory.shared.entries().map { entry -> [String: Any] in
            let gone = !entry.paths.isEmpty && !entry.paths.contains { FileManager.default.fileExists(atPath: $0) }
            return [
                "id": entry.id, "direction": entry.direction.rawValue, "outcome": entry.outcome.rawValue, "outcomeText": SuperDropHistoryText.outcome(entry),
                "peer": SuperDropHistoryText.peer(entry), "peerName": entry.peerName, "what": SuperDropHistoryText.what(entry),
                "summary": SuperDropHistoryText.summary(entry), "names": entry.names, "paths": entry.paths, "size": entry.size,
                "reason": entry.reason ?? "", "gone": gone, "canShow": !entry.paths.isEmpty && !gone, "date": entry.date.timeIntervalSince1970,
            ]
        }
        return [
            "serviceStarts": SuperDropService.shared.startCount, "inUse": SuperDropService.shared.isInUse,
            "menu": result.entries.map { ["id": $0.id.string, "name": $0.name, "trusted": $0.isTrusted, "enabled": $0.isEnabled] as [String: Any] },
            "menuHidden": result.hidden,
            "sidebarRows": sidebar.entries.map { ["id": $0.id.string, "name": $0.name, "trusted": $0.isTrusted, "enabled": $0.isEnabled] as [String: Any] },
            "sidebarMore": sidebar.hidden > 0,
            "choose": ["active": mode.isActive, "strip": mode.isActive ? mode.strip : "", "names": mode.names, "chosen": mode.chosen],
            "drop": ["target": light.target?.string ?? "", "accepts": light.accepts, "entered": light.entered],
            "ways": SuperDropSendAnywhere.log,
            "historyShown": SuperDropHistoryPage.shared.isShown,
            "history": history,
            "historyShow": SuperDropHistory.shared.lastShown,
            "refusal": SuperDropSendAnywhere.lastRefusal,
        ]
    }
}
